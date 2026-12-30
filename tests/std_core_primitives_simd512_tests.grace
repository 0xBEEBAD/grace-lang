// The native backend supports 512-bit vectors on targets that split
// them into smaller hardware registers. Check high lanes explicitly.
use std.simd.{i32x16, f32x16}

test "512-bit integer and floating-point comparisons cover all 16 lanes" {
    let i = i32x16.zero().with_lane(15, -1)
    let iz = i32x16.zero()
    assert i.ne(iz).bitmask() == 0x8000
    assert i.ge(iz).bitmask() == 0x7FFF
    assert i.le(iz).count_ones() == 16

    let f = f32x16.zero().with_lane(12, 2.5)
    let fz = f32x16.zero()
    assert f.ne(fz).bitmask() == 0x1000
    assert f.ge(fz).count_ones() == 16
    assert f.le(fz).bitmask() == 0xEFFF
}
