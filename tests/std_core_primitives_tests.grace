// Numerical reference values are binary64 results. Exercise tiny and huge
// arguments explicitly so absolute tolerances cannot hide underflow.
use std.bits
use std.math
use std.mem
use std.rand
use std.rand.{Rng}
use std.simd.{i32x4, i32x8, f32x4, f32x8, i64x2, i64x4, f64x2, f64x4}
use std.test

test "integer powers, roots and alignment boundaries" {
    let max = 0x7FFFFFFFFFFFFFFF
    assert math.isqrt(0) == 0
    assert math.isqrt(2) == 1
    assert math.isqrt(9223372030926249000) == 3037000498
    assert math.isqrt(9223372030926249001) == 3037000499
    assert math.isqrt(max) == 3037000499
    assert math.pow(max, 1) == max
    assert math.pow(2, 62) == 1 << 62
    assert math.div_ceil(max, 2) == 1 << 62
    assert math.div_ceil(-7, 3) == -2 && math.div_ceil(-6, 3) == -2
    assert math.div_ceil(0x8000000000000000, 1) == 0x8000000000000000
    assert mem.align_down(513, 64) == 512
    assert mem.align_up(513, 64) == 576
    assert mem.padding_for(513, 64) == 63
    assert mem.padding_for(512, 64) == 0
    assert mem.padding_for(max, 4096) == 1
    assert mem.align_down(-3, 8) == -8
    assert mem.is_aligned(mem.align_down(max, 4096), 4096)
    assert mem.min_i64(-1, 0) == -1 && mem.max_i64(-1, 0) == 0
    assert mem.clamp_i64(-7, 0, 10) == 0
    assert mem.clamp_i64(5, 0, 10) == 5
    assert mem.clamp_i64(99, 0, 10) == 10
    assert mem.kb(1024) == mem.mb(1)
    assert mem.mb(1024) == mem.gb(1)
}

test "float constants, signed zero and ties away from zero" {
    let nz = math.f64_from_bits(0x8000000000000000)
    assert math.is_nan(math.NAN)
    assert math.is_inf(math.INF) && math.is_inf(math.NEG_INF)
    assert math.NEG_INF < 0.0 && math.INF > 0.0
    assert !math.is_finite(math.NAN) && !math.is_finite(math.NEG_INF)
    assert math.is_finite(math.f64_from_bits(0x7FEFFFFFFFFFFFFF))
    assert math.f64_to_bits(math.floor(nz)) == 0x8000000000000000
    assert math.f64_to_bits(math.ceil(-0.25)) == 0x8000000000000000
    assert math.f64_to_bits(math.trunc(-0.25)) == 0x8000000000000000
    assert math.f64_to_bits(math.round(-0.25)) == 0x8000000000000000
    assert math.round(0.49999999999999994) == 0.0
    assert math.round(-0.49999999999999994) == 0.0
    assert math.round(-0.5) == -1.0 && math.round(2.5) == 3.0
    assert math.trunc(-1.25) == -1.0 && math.fract(-1.25) == -0.25
    assert math.fract(1.25) == 0.25 && math.is_nan(math.fract(math.INF))
    assert math.copysign(10.0, nz) == -10.0
}

test "binary16 ties, subnormals and all finite round trips" {
    assert math.f32_to_f16(math.f32_from_bits(0x33000000)) == 0
    assert math.f32_to_f16(math.f32_from_bits(0x33000001)) == 1
    assert math.f32_to_f16(math.f32_from_bits(0xB3000001)) == 0x8001
    assert math.f32_to_f16(1.00048828125) == 0x3C00
    assert math.f32_to_f16(1.00146484375) == 0x3C02
    assert math.f32_to_f16(65520.0) == 0x7C00
    var h: i64 = 0
    while h < 65536 {
        let x = math.f16_to_f32(h)
        if (h & 0x7FFF) > 0x7C00 {
            assert math.is_nan(x)
        } else {
            assert math.f32_to_f16(x) == h
        }
        h += 1
    }
}

test "base two exponential and logarithm across every representable power" {
    var n: i64 = -1074
    while n <= 1023 {
        let expected = if n < -1022 { 1 << (n + 1074) } else { (n + 1023) << 52 }
        let x = math.exp2(n as f64)
        assert math.f64_to_bits(x) == expected
        assert math.log2(x) == (n as f64)
        n += 1
    }
    assert math.exp2(-1075.0) == 0.0
    assert math.exp2(1024.0) == math.INF
    test.assert_approx_f64(math.exp2(1023.75) / 1.5116737128319338e308, 1.0, 5.0e-16)
    test.assert_approx_f64(math.exp(709.5) / 1.3549863193146328e308, 1.0, 5.0e-16)
    assert math.exp(710.0) == math.INF && math.exp(math.NEG_INF) == 0.0
}

test "logarithms and small relative increments" {
    test.assert_approx_f64(math.log(1.41260621926665), 0.3454363806919339, 1.2e-16)
    test.assert_approx_f64(math.log2(1.41260621926665), 0.4983593533668851, 1.2e-16)
    test.assert_approx_f64(math.log10(1000.0), 3.0, 1.0e-15)
    test.assert_approx_f64(math.log1p(-0.25), -0.2876820724517809, 1.0e-16)
    test.assert_approx_f64(math.expm1(0.5), 0.6487212707001282, 2.0e-16)
    assert math.expm1(1.0e-22) == 1.0e-22 && math.log1p(-1.0e-22) == -1.0e-22
    assert math.log(0.0) == math.NEG_INF && math.log1p(-1.0) == math.NEG_INF
    assert math.log(math.INF) == math.INF && math.expm1(math.NEG_INF) == -1.0
    assert math.is_nan(math.log1p(-1.1)) && math.is_nan(math.log2(-1.0))
    assert math.is_nan(math.log10(-2.0)) && math.is_nan(math.exp(math.NAN))
}

test "trigonometric reduction at quadrant boundaries and huge arguments" {
    let nz = math.f64_from_bits(0x8000000000000000)
    assert math.f64_to_bits(math.sin(nz)) == 0x8000000000000000
    assert math.f64_to_bits(math.tan(nz)) == 0x8000000000000000
    test.assert_approx_f64(math.sin(math.PI), 1.2246467991473532e-16, 1.0e-30)
    test.assert_approx_f64(math.cos(math.FRAC_PI_2), 6.123233995736766e-17, 1.0e-30)
    test.assert_approx_f64(math.tan(math.FRAC_PI_4), 1.0, 5.0e-16)
    test.assert_approx_f64(math.sin(524288.0), 0.1676180272206543, 3.0e-16)
    test.assert_approx_f64(math.sin(524289.0), 0.9201302731771119, 3.0e-16)
    test.assert_approx_f64(math.cos(18014398509481984.0), -0.4413505874729857, 3.0e-16)
    test.assert_approx_f64(math.tan(-1.0e100), 0.4116229628832498, 3.0e-16)
    test.assert_approx_f64(math.cos(1.0e300), -0.5753861119575491, 3.0e-16)
    let largest = math.f64_from_bits(0x7FEFFFFFFFFFFFFF)
    test.assert_approx_f64(math.sin(largest), 0.004961954789184062, 3.0e-18)
    assert math.is_nan(math.sin(math.INF)) && math.is_nan(math.cos(math.NEG_INF))
    assert math.is_nan(math.tan(math.NAN))
}

test "inverse trigonometry, signed zero quadrants and domains" {
    let nz = math.f64_from_bits(0x8000000000000000)
    test.assert_approx_f64(math.atan(1.0), math.FRAC_PI_4, 2.0e-16)
    test.assert_approx_f64(math.asin(-0.5), -math.PI / 6.0, 3.0e-16)
    test.assert_approx_f64(math.acos(-0.5), 2.0 * math.PI / 3.0, 6.0e-16)
    assert math.atan2(nz, nz) == -math.PI
    assert math.atan2(0.0, nz) == math.PI
    assert math.f64_to_bits(math.atan2(nz, 1.0)) == 0x8000000000000000
    assert math.atan2(-1.0, 0.0) == -math.FRAC_PI_2
    assert math.atan2(math.INF, math.NEG_INF) == 3.0 * math.FRAC_PI_4
    test.assert_approx_f64(math.atan2(-1.0, -1.0), -3.0 * math.FRAC_PI_4, 5.0e-16)
    assert math.is_nan(math.asin(1.1)) && math.is_nan(math.acos(-1.1))
    assert math.is_nan(math.atan2(1.0, math.NAN))
}

test "hyperbolic functions at small and extreme inputs" {
    assert math.sinh(1.0e-22) == 1.0e-22 && math.tanh(-1.0e-22) == -1.0e-22
    test.assert_approx_f64(math.cosh(710.0) / 1.1169973830808555e308, 1.0, 6.0e-16)
    test.assert_approx_f64(math.sinh(-710.0) / 1.1169973830808555e308, -1.0, 6.0e-16)
    test.assert_approx_f64(math.asinh(math.sinh(-1.25)), -1.25, 5.0e-16)
    test.assert_approx_f64(math.acosh(math.cosh(0.5)), 0.5, 5.0e-16)
    test.assert_approx_f64(math.atanh(math.tanh(0.75)), 0.75, 5.0e-16)
    assert math.acosh(1.0) == 0.0 && math.atanh(-1.0) == math.NEG_INF
    assert math.is_nan(math.acosh(0.5)) && math.is_nan(math.atanh(1.5))
    assert math.tanh(math.INF) == 1.0 && math.tanh(math.NEG_INF) == -1.0
}

test "real powers, negative exponents and scaled roots" {
    let nz = math.f64_from_bits(0x8000000000000000)
    assert math.powf(math.NAN, 0.0) == 1.0 && math.powf(1.0, math.NAN) == 1.0
    assert math.powf(-2.0, 3.0) == -8.0 && math.powf(-2.0, -2.0) == 0.25
    assert math.is_nan(math.powf(-2.0, 0.5))
    assert math.powf(nz, -3.0) == math.NEG_INF
    assert math.f64_to_bits(math.powf(nz, 3.0)) == 0x8000000000000000
    assert math.powf(1.0e200, 1.0e300) == math.INF
    assert math.powf(1.0e-200, 1.0e300) == 0.0
    assert math.powf(2.0, -1074.0) == math.f64_from_bits(1)
    assert math.powf(1.0e155, -2.0) == 1.0e-310
    test.assert_approx_f64(math.powf(0.3700536261259728, 60.0) / 1.2470384692010012e-26, 1.0, 4.0e-16)
    test.assert_approx_f64(math.powf(1.0000000000000002, 4503599627370496.0), math.E, 1.0e-15)
    test.assert_approx_f64(math.powf(1.01, 1000.0), 20959.155637813845, 1.0e-11)
    assert math.cbrt(-27.0) == -3.0 && math.cbrt(math.f64_from_bits(1)) == math.exp2(-358.0)
    assert math.hypot(3.0, 4.0) == 5.0 && math.hypot(math.INF, math.NAN) == math.INF
    test.assert_approx_f64(math.hypot(3.0e200, -4.0e200) / 1.0e200, 5.0, 2.0e-15)
    test.assert_approx_f64(math.hypot(3.0e-200, 4.0e-200) / 1.0e-200, 5.0, 2.0e-15)
}

test "unsigned LEB128 and signed ZigZag cover all 64 bit widths" {
    var encoded = Bytes.new()
    var used = Vec.new()
    bits.varint_encode(mut encoded, 624485)
    assert encoded.len() == 3
    assert encoded[0] == 0xE5 && encoded[1] == 0x8E && encoded[2] == 0x26
    assert bits.varint_decode(encoded, 0, mut used) == 624485
    assert used.len() == 1 && used[0] == 3
    assert bits.varint_len(0) == 1 && bits.varint_len(-1) == 10
    var i: i64 = 0
    while i < 64 {
        let x = 1 << i
        let start = encoded.len()
        bits.varint_encode(mut encoded, x)
        let len = encoded.len() - start
        assert len == i / 7 + 1 && bits.varint_len(x) == len
        assert bits.varint_decode(encoded, start, mut used) == x
        assert used[0] == len
        let signed_start = encoded.len()
        bits.svarint_encode(mut encoded, ~x)
        assert bits.svarint_decode(encoded, signed_start, mut used) == ~x
        assert used[0] == encoded.len() - signed_start
        i += 1
    }
    let start = encoded.len()
    bits.svarint_encode(mut encoded, 0x8000000000000000)
    assert bits.varint_decode(encoded, start, mut used) == -1 && used[0] == 10
    assert bits.svarint_decode(encoded, start, mut used) == 0x8000000000000000
    assert used[0] == 10 && used.len() == 1
}

test "varint failures reset the length without consuming following bytes" {
    var src = Bytes.new()
    var used = Vec.new()
    assert bits.varint_decode(src, 0, mut used) == 0 && used[0] == 0
    src.push(0)
    assert bits.varint_decode(src, 0, mut used) == 0 && used[0] == 1
    assert bits.varint_decode(src, -1, mut used) == 0 && used[0] == 0
    assert bits.varint_decode(src, 1, mut used) == 0 && used[0] == 0
    var i = 0
    while i < 9 {
        src.push(0xFF)
        assert bits.varint_decode(src, 1, mut used) == 0 && used[0] == 0
        i += 1
    }
    src.push(2)
    src.push(7)
    assert bits.svarint_decode(src, 1, mut used) == 0 && used[0] == 0
    src[10] = 0x80
    assert bits.varint_decode(src, 1, mut used) == 0 && used[0] == 0
    assert bits.varint_decode(src, 11, mut used) == 7 && used[0] == 1
}

test "unsigned carry and borrow chain across word boundaries" {
    var carry = Vec.new()
    assert bits.add_carry(-1, 0, 1, mut carry) == 0 && carry[0] == 1
    let cin = carry[0]
    assert bits.add_carry(-1, -1, cin, mut carry) == -1 && carry[0] == 1
    assert bits.add_carry(0x7FFFFFFFFFFFFFFF, 1, 0, mut carry) == 0x8000000000000000
    assert carry[0] == 0
    assert bits.sub_borrow(0, -1, 1, mut carry) == 0 && carry[0] == 1
    let bin = carry[0]
    assert bits.sub_borrow(0, 0, bin, mut carry) == -1 && carry[0] == 1
    assert bits.sub_borrow(-1, 0, 1, mut carry) == -2 && carry[0] == 0
}

test "two-lane integer vectors, unaligned I/O and mask reductions" {
    var buf = Bytes.zeroed(18)
    let a = i64x2.splat(-10).with_lane(1, 0x123456789ABCDEF)
    let b = i64x2.zero()
    a.store(mut buf, 1)
    assert buf[0] == 0 && buf[17] == 0
    let x = i64x2.load(buf, 1)
    assert x.eq(a).all() && x.ne(a).none()
    assert x.lane(0) == -10 && x.lane(1) == 0x123456789ABCDEF
    assert x.le(b).bitmask() == 1 && x.ge(b).bitmask() == 2
    assert x.lt(b).any() && x.gt(b).first_set() == 1
    assert x.ne(a).first_set() == -1 && x.ge(b).count_ones() == 1
    assert x.min(b).reduce_add() == -10
    assert x.max(b).reduce_min() == 0
    assert x.reduce_max() == 0x123456789ABCDEF
    var v = Vec.zeroed(4)
    x.store_vec(mut v, 1)
    assert i64x2.load_vec(v, 1).eq(a).all()
}

test "two and four lane double vectors, floating reductions and selection" {
    var v = Vec[f64].zeroed(4)
    let a = f64x2.splat(-4.0).with_lane(1, 9.0)
    let b = a.abs().sqrt()
    let c = b.fma(f64x2.splat(2.0), f64x2.splat(1.0))
    assert c.lane(0) == 5.0 && c.lane(1) == 7.0
    assert c.reduce_add() == 12.0 && c.reduce_min() == 5.0 && c.reduce_max() == 7.0
    let mask = a.ge(f64x2.zero())
    assert mask.select(a, b).reduce_add() == 11.0
    assert a.ne(b).all() && a.le(b).bitmask() == 1
    assert a.min(b).lane(0) == -4.0 && a.max(b).lane(0) == 2.0
    c.store_vec(mut v, 2)
    assert f64x2.load_vec(v, 2).eq(c).all()
    var buf = Bytes.zeroed(20)
    c.store(mut buf, 3)
    assert f64x2.load(buf, 3).eq(c).all()

    let d = f64x4.splat(1.0).with_lane(3, -2.0)
    let z = f64x4.zero()
    let m = d.le(z)
    assert m.any() && !m.all() && m.count_ones() == 1
    assert m.first_set() == 3 && m.bitmask() == 8
    assert d.ne(d).none() && d.ge(z).bitmask() == 7
    assert m.select(z, d).reduce_add() == 3.0
    let ints = i64x4.splat(3).with_lane(1, -3)
    assert ints.ne(i64x4.splat(3)).bitmask() == 2
    assert ints.ge(i64x4.zero()).count_ones() == 3
    assert ints.le(i64x4.zero()).first_set() == 1
}

test "32-bit SIMD comparisons retain each lane width" {
    let a = i32x4.splat(-1)
    let b = i32x8.splat(1)
    assert a.le(a).all() && a.ge(i32x4.zero()).none() && a.ne(i32x4.zero()).count_ones() == 4
    assert b.le(b).all() && b.ge(i32x8.zero()).all() && b.ne(i32x8.zero()).count_ones() == 8
    let x = f32x4.splat(-1.0)
    let y = f32x8.splat(1.0)
    assert x.le(x).all() && x.ge(f32x4.zero()).none() && x.ne(f32x4.zero()).count_ones() == 4
    assert y.le(y).all() && y.ge(f32x8.zero()).all() && y.ne(f32x8.zero()).count_ones() == 8
}

test "SplitMix64 and Xoshiro256++ deterministic samples" {
    assert rand.splitmix64(0) == 0xE220A8397B1DCDAF
    assert rand.splitmix64(42) == 0xBDD732262FEB6E95
    var rng = Rng.seeded(42)
    assert rand.next_f64(mut rng) == 0.8143051451229099
    assert !rand.next_bool(mut rng)
    assert rand.next_bool(mut rng)
    assert rand.range_f64(mut rng, 4.0, 4.0) == 4.0
    assert rand.range_f64(mut rng, 5.0, 1.0) == 5.0
    assert rng.next_i64() == 0xB37D9F600CD835B8
}

test "an OS-seeded generator supports the usual Rng operations" {
    var rng = Rng.from_entropy()
    let sample = rand.next_f64(mut rng)
    assert sample >= 0.0 && sample < 1.0
    let n = rng.range(-16, 16)
    assert n >= -16 && n < 16
    var buf = Bytes.zeroed(13)
    rng.fill_bytes(mut buf)
    assert buf.len() == 13
}

test "floating random ranges stay half-open at extreme and adjacent bounds" {
    var rng = Rng.seeded(42)
    let largest = math.f64_from_bits(0x7FEFFFFFFFFFFFFF)
    let next = math.f64_from_bits(0x3FF0000000000001)
    let tiny = math.f64_from_bits(1)
    let wide = rand.range_f64(mut rng, -largest, largest)
    test.assert_approx_f64(wide / largest, 0.6286102902458198, 4.0e-16)
    var i = 0
    while i < 100 {
        assert rand.range_f64(mut rng, 1.0, next) == 1.0
        assert rand.range_f64(mut rng, -next, -1.0) == -next
        assert rand.range_f64(mut rng, -tiny, 0.0) == -tiny
        let x = rand.range_f64(mut rng, -largest, largest)
        assert x >= -largest && x < largest
        i += 1
    }
    assert math.is_nan(rand.range_f64(mut rng, 0.0, math.INF))
}

test "Gaussian samples and shuffling preserve deterministic state" {
    var a = Rng.seeded(17)
    var b = Rng.seeded(17)
    var sum = 0.0
    var sq = 0.0
    var i = 0
    while i < 4096 {
        let x = rand.next_gaussian(mut a)
        assert math.is_finite(x) && x == rand.next_gaussian(mut b)
        sum = sum + x
        sq = sq + x * x
        i += 1
    }
    test.assert_approx_f64(sum / 4096.0, 0.0, 0.06)
    test.assert_approx_f64(sq / 4096.0, 1.0, 0.08)
    var v = Vec.new()
    rand.shuffle_vec(mut v, mut a)
    i = 0
    while i < 32 {
        v.push(i)
        i += 1
    }
    rand.shuffle_vec(mut v, mut a)
    var seen: i64 = 0
    i = 0
    while i < 32 {
        seen = seen | (1 << v[i])
        i += 1
    }
    assert seen == 0xFFFFFFFF
}

test "assertion helpers compare values and buffer contents" {
    test.assert_eq(17, 17)
    test.assert_ne(1, 2)
    test.assert_lt(0, 1)
    test.assert_le(-2, -2)
    test.assert_gt(7, 3)
    test.assert_ge(7, 7)
    test.assert_true(true)
    test.assert_false(false)
    test.assert_eq_str("Grace", "Grace")
    test.assert_ne_str("Grace", "grace")
    test.assert_contains("Grace tests", "ace")
    test.assert_approx_f64(0.5, 0.75, 0.25)
    test.assert_approx_f64(math.INF, math.INF, 0.0)
    let a = Bytes.from_str("abc")
    let b = Bytes.from_str("abc")
    test.assert_eq_bytes(a, b)
}

test "StringBuilder reserves additional space and appends a byte range" {
    var sb = StringBuilder.with_capacity(0)
    assert sb.capacity() == 0
    sb.push_str("n=")
    sb.reserve(128)
    let capacity = sb.capacity()
    assert capacity >= sb.len() + 128
    sb.push_i64(-9223372036854775807 - 1)
    let bytes = Bytes.from_str("abc/雪")
    sb.push_bytes_slice(bytes, 3, bytes.len())
    sb.reserve(0)
    assert sb.capacity() == capacity
    assert sb.finish() == "n=-9223372036854775808/雪"
    sb.clear()
    sb.push_i64(7)
    assert sb.len() == 1 && sb.finish() == "7" && sb.capacity() == capacity
}
