// Cross-module native lowering regression tests. Exercise with --backend native
// in both debug and release builds.
use std.bits
use std.str
use std.math
use std.simd.{u8x32, i32x16, f32x8, f32x16}

struct GuardFirst { guard: i64, width: f64, height: f64 }
struct GuardLast { width: f64, height: f64, guard: i64 }

test "casts retain the destination layout for field loads and stores" {
    let guard = GuardFirst { guard: 42, width: 20.0, height: 2.0 }
    let original = GuardLast { width: 1.0, height: 3.0, guard: guard.guard }
    var target = original as GuardLast
    target.width = 128.0
    target.height = target.width / 2.0
    assert original.width == 128.0 && original.height == 64.0
    assert original.guard == 42
}

fn ratio(n: f64, d: f64) -> f64 throws str {
    if d == 0.0 { throw "denominator" }
    n / d
}

fn relay_ratio(n: f64, d: f64) -> f64 throws str { try ratio(n, d) }

fn format_ratio(n: f64, d: f64) -> str {
    let value = relay_ratio(n, d) catch message => {
        assert message.len() == 11
        return message
    }
    str.from_f64(value, 2)
}

test "a floating return carries a typed string error through rethrow and catch" {
    assert format_ratio(2.0, 0.0) == "denominator"
    assert format_ratio(2.0, 4.0) == "0.50"
}

fn lower_accumulate(mut total: i64, value: i64) {
    total += value
}

fn lower_race(a: i64, b: i64) -> i64 with task.Async + Clock {
    task.race({ task.sleep(a); 11 }, { task.sleep(b); 22 })
}

test "captured task.race branches advance the virtual clock once" {
    with task.deterministic(seed: 0) {
        assert(lower_race(40.ms, 10.ms) == 22)
        assert(Clock.now() == 10.ms)
        assert(lower_race(5.ms, 5.ms) == 11)
        assert(Clock.now() == 15.ms)
    }
}

test "string iteration, mut scalar parameters and short circuit" {
    var total = 0
    for byte in "Grace" { lower_accumulate(mut total, byte) }
    assert(total == 71 + 114 + 97 + 99 + 101)
    assert(("abc" ?? "xyz") == "abc")
    assert(("" ?? "xyz") == "xyz")
    var n = 0
    while n < 10 {
        n += 1
        if n % 2 == 0 { continue }
        if n > 5 { break }
        total += n
    }
    assert(total == 491)
}

test "scalar fma and 32-bit rotations preserve value widths with SIMD imported" {
    assert(math.fma(2.5, 3.0, 5.25) == 12.75)
    assert(bits.rotl32(0xAABBCCDD81234567, 1) == 0x02468ACF)
    assert(bits.rotr32(0x80000001, 33) == 0xC0000000)
}

test "dynamic SIMD lane indices address exactly one element" {
    var i = 0
    while i < 8 {
        let a = u8x32.splat(42).with_lane(i + 16, i)
        let b = f32x8.splat(-5.0).with_lane(i, (i as f64) + 0.5)
        assert(a.lane(i + 16) == i && a.lane(i) == 42)
        assert(b.lane(i) == (i as f64) + 0.5)
        i += 1
    }
}

fn lower_scale(x: f32x16, y: f32x16) -> f32x16 {
    x.fma(y, f32x16.splat(1.0))
}

test "paired AVX2 values retain both halves through calls, masks and stores" {
    let lo = f32x8.splat(2.0)
    let hi = f32x8.splat(3.0)
    let src = lo.concat(hi)
    let result = lower_scale(src, f32x16.splat(4.0))
    assert(result.lane(0) == 9.0 && result.lane(15) == 13.0)
    let cond = result.gt(f32x16.splat(10.0))
    assert(cond.bitmask() == 0xff00)
    assert(cond.first_set() == 8 && cond.count_ones() == 8)
    let picked = cond.select(src, result)
    assert(picked.reduce_add() == 96.0)
    var numbers = Vec[i32].zeroed(20)
    let words = picked.to_i32x16().with_lane(12, -2)
    words.store_vec(mut numbers, 2)
    let round = i32x16.load_vec(numbers, 2)
    assert(round.lane(0) == 9 && round.lane(12) == -2 && round.lane(15) == 3)
    assert(round.reduce_add() == 91)
    assert(words.lane(12) == -2 && src.lane(12) == 3.0)
}

enum LowerItem {
    Empty,
    Value(i64),
}

test "conjunction binds a pattern on its rhs without shadowing the enclosing scope" {
    let n = 7
    with Arena.new() {
        let ok = LowerItem.Value(42) is .Value(n) && n > 30
        assert ok && n == 7
        let missing = LowerItem.Empty is .Value(n) && n < 30
        assert !missing && n == 7
    }
}
