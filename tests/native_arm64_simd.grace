// Cross-build with --backend native --target linux-arm64 and run directly
// or under qemu-aarch64-static. Also exercises the same code on Apple Silicon.
use std.simd.{u8x16, u8x32, i32x4, i32x8, i64x4, f32x8, f64x4}

fn signed_byte(x: i64) -> i64 {
    if x >= 128 { x - 256 } else { x }
}

fn byte_dots() {
    var left = Bytes.zeroed(35)
    var right = Bytes.zeroed(35)
    var pairs = Vec[i64].zeroed(16)
    var mixed = Vec[i64].zeroed(16)
    var total = 0
    var total_mixed = 0
    var sum = 0
    var i = 0
    while i < 32 {
        let a = (i * 67 + 128) & 255
        let b = (i * 29 + 131) & 255
        left[i + 1] = a
        right[i + 3] = b
        let product = signed_byte(a) * signed_byte(b)
        let unsigned_product = a * signed_byte(b)
        pairs[i / 2] += product
        mixed[i / 2] += unsigned_product
        total += product
        total_mixed += unsigned_product
        sum += signed_byte(a)
        i += 1
    }
    let lo = u8x16.load(left, 1)
    let hi = u8x16.load(left, 17)
    let a = lo.concat(hi)
    let b = u8x32.load(right, 3)
    assert a.eq(u8x32.load(left, 1)).all()
    assert a.sum_i8() == sum
    assert a.dot_i8(b) == total && a.dot_u8_i8(b) == total_mixed
    assert lo.dot_i8(u8x16.load(right, 3)) + hi.dot_i8(u8x16.load(right, 19)) == total
    let x = a.dot_i8_vec(b)
    let y = a.dot_u8_i8_vec(b)
    let p = a.dot_i8_vec16(b)
    let q = a.dot_u8_i8_vec16(b)
    i = 0
    while i < 8 {
        assert x.lane(i) == pairs[i] + pairs[i + 8]
        assert y.lane(i) == mixed[i] + mixed[i + 8]
        assert p.lane(i) == pairs[i] && p.lane(i + 8) == pairs[i + 8]
        assert q.lane(i) == mixed[i] && q.lane(i + 8) == mixed[i + 8]
        i += 1
    }
    // Q4 unpacking used in the GGUF inner loop.
    let bytes = (lo & u8x16.splat(15)).concat(lo >> u8x16.splat(4))
    i = 0
    while i < 16 {
        assert bytes.lane(i) == (left[i + 1] & 15)
        assert bytes.lane(i + 16) == (left[i + 1] >> 4)
        i += 1
    }
}

fn pack_and_widen() {
    var data = Bytes.zeroed(34)
    var i = 0
    while i < 32 {
        data[i + 1] = (i * 57 + 130) & 255
        i += 1
    }
    let a = i32x8.load_i8(data, 1)
    let b = i32x8.load_u8(data, 9) + i32x8.splat(256)
    let c = i32x8.load_i8(data, 17)
    let d = i32x8.load_u8(data, 25)
    let packed = u8x32.pack_i32x8(a, b, c, d)
    assert packed.eq(u8x32.load(data, 1)).all()
    assert a.lane(0) == -126 && c.lane(7) == signed_byte(data[24])
    assert b.lane(0) == data[9] + 256 && d.lane(7) == data[32]
    let sh = i32x8.load_i16(data, 1)
    let uh = i32x8.load_u16(data, 1)
    i = 0
    while i < 8 {
        let raw = data[1 + 2 * i] | (data[2 + 2 * i] << 8)
        let signed = if raw >= 32768 { raw - 65536 } else { raw }
        assert sh.lane(i) == signed && uh.lane(i) == raw
        i += 1
    }
    assert i32x4.load_i8(data, 1).lane(3) == signed_byte(data[4])
    assert i32x4.load_u16(data, 1).lane(3) == uh.lane(3)
    assert i32x4.load_i16(data, 1).lane(0) == sh.lane(0)
    assert sh.to_f32x8().to_i32x8().eq(sh).all()
    assert i32x8.splat(0x7fffffff).reduce_add() == 17179869176
    assert i32x8.splat(-2147483648).reduce_add() == -17179869184
}

fn lane_arithmetic() {
    let a = u8x32.splat(254).with_lane(15, 1).with_lane(31, 0)
    let b = u8x32.splat(2)
    let mask = a.lt(b)
    assert mask.bitmask() == 0x80008000 && mask.count_ones() == 2
    assert mask.first_set() == 15 && a.ne(a).first_set() == -1
    assert mask.select(a, b).eq(a.min(b)).all()
    assert a.max(b).reduce_min() == 2 && a.sat_add(b).reduce_max() == 255
    assert a.sat_sub(b).reduce_add() == 30 * 252
    assert((a * b).lane(30) == 252 && (a / b).lane(30) == 127)
    let counts = u8x32.splat(9).with_lane(15, 15).with_lane(17, 8)
    assert((a >> counts).lane(17) == 254 && (a << counts).lane(15) == 128)
    let x = i64x4.splat(-9).with_lane(1, 0x100000003).with_lane(3, 19)
    let y = i64x4.splat(0x200000005)
    let z = x * y
    assert z.lane(1) == 0xb0000000f && z.lane(2) == -9 * 0x200000005
    assert x.gt(i64x4.zero()).bitmask() == 10
    assert x.min(y).reduce_min() == -9 && x.max(y).reduce_max() == 0x200000005
    let shifts = i64x4.splat(65).with_lane(1, 32).with_lane(3, -1)
    let shifted = x >> shifts
    assert shifted.lane(0) == -5 && shifted.lane(1) == 1 && shifted.lane(3) == 0
    let v = i32x8.splat(-77).with_lane(6, 81)
    assert((v / i32x8.splat(5)).lane(0) == -15)
    assert((v >> i32x8.splat(35)).lane(6) == 10)
    assert v.reduce_min() == -77 && v.reduce_max() == 81
}

fn floating_point() {
    let a = f32x8.splat(-4.0).with_lane(0, 9.0).with_lane(7, 16.0)
    let b = a.abs().sqrt().fma(f32x8.splat(2.5), f32x8.splat(0.25))
    assert b.lane(0) == 7.75 && b.lane(7) == 10.25
    assert b.reduce_min() == 5.25 && b.reduce_max() == 10.25 && b.reduce_add() == 49.5
    assert b.to_i32x8().reduce_add() == 47
    let m = a.le(f32x8.zero())
    assert m.bitmask() == 0x7e && m.select(a, b).lane(7) == 10.25
    let x = f64x4.splat(3.0).with_lane(2, -16.0)
    let y = (x / f64x4.splat(2.0)).fma(f64x4.splat(2.0), f64x4.splat(-1.0))
    assert y.reduce_add() == -11.0 && y.reduce_min() == -17.0 && y.reduce_max() == 2.0
    assert y.lt(f64x4.zero()).bitmask() == 4 && x.abs().sqrt().lane(2) == 4.0
    var out = Bytes.zeroed(34)
    y.store(mut out, 1)
    assert f64x4.load(out, 1).eq(y).all()
    assert out[0] == 0 && out[33] == 0
}

fn main() -> i64 {
    byte_dots()
    pack_and_widen()
    lane_arithmetic()
    floating_point()
    0
}
