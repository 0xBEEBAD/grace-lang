//! Grace v0.5.0 Wave 1 Tests:
//! - 24-byte 23B-SSO `Str`, zero-copy 16-byte `StrSlice`, interior NUL safety, `s[a..b]` slicing
//! - `usize`/`isize`, lossless `T.from(x)`, `T.try_from(x)`, `.truncate[T]()`, `.saturate[T]()`,
//!   `.bitcast[T]()`, `.wrapping_*`, `.saturating_*`, `.checked_*`, `@overflow(wrap)`
//! - `std.ops` algebraic operator overloading (`+`, `-`, `*`, `/`, `%`, `-x`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `x[i]`, `+=`)
//! - Lazy zero-silent-clone `std.iter` pipelines + `for x in it` protocol
//! - Insertion-order-preserving `IndexMap[K, V]` & `IndexSet[T]`

use std.prelude.{Ordering}
use std.str
use std.str.{Str, StrSlice}
use std.ops.{Add, Sub, Mul, Neg, Index}
use std.iter
use std.collections.{IndexMap, IndexSet}

copy struct Vec2 {
    pub x: i64,
    pub y: i64,
}

impl Add for Vec2 {
    pub fn add(self, rhs: Vec2) -> Vec2 {
        Vec2 { x: self.x + rhs.x, y: self.y + rhs.y }
    }
}

impl Sub for Vec2 {
    pub fn sub(self, rhs: Vec2) -> Vec2 {
        Vec2 { x: self.x - rhs.x, y: self.y - rhs.y }
    }
}

impl Mul for Vec2 {
    pub fn mul(self, rhs: Vec2) -> Vec2 {
        Vec2 { x: self.x * rhs.x, y: self.y * rhs.y }
    }
}

impl Neg for Vec2 {
    pub fn neg(self) -> Vec2 {
        Vec2 { x: -self.x, y: -self.y }
    }
}

impl Eq for Vec2 {
    pub fn eq(self, other: Vec2) -> bool {
        self.x == other.x && self.y == other.y
    }
}

impl Ord for Vec2 {
    pub fn cmp(self, other: Vec2) -> Ordering {
        let a = self.x * self.x + self.y * self.y
        let b = other.x * other.x + other.y * other.y
        if a < b { Ordering.Less } else if a > b { Ordering.Greater } else { Ordering.Equal }
    }
}

impl Index[i64, i64] for Vec2 {
    pub fn index(self, idx: i64) -> i64 {
        if idx == 0 { self.x } else { self.y }
    }
}

test "23B SSO Str and zero-copy StrSlice with interior NUL safety" {
    let empty = Str.new()
    assert empty.is_inline()
    assert empty.len() == 0
    assert empty.is_empty()

    var s = Str.from("hello, grace!")
    assert s.is_inline()
    assert s.len() == 13
    assert s.eq_str("hello, grace!")

    // Exactly 23 bytes stays inline!
    let s23 = Str.from("12345678901234567890123")
    assert s23.is_inline()
    assert s23.len() == 23
    assert s23.eq_str("12345678901234567890123")

    // 24 bytes promotes cleanly to heap with RAII __drop
    var s24 = Str.from("123456789012345678901234")
    assert !s24.is_inline()
    assert s24.len() == 24
    s24.push_str("-tail")
    assert s24.len() == 29
    assert s24.eq_str("123456789012345678901234-tail")

    // Inline -> heap growth via push_str & push_byte
    s.push_str(" v0.5.0-sso-test")
    assert !s.is_inline()
    assert s.len() == 29
    assert s.eq_str("hello, grace! v0.5.0-sso-test")

    // Interior NUL safety in Str and StrSlice
    var b = Bytes.new()
    b.push_byte(65); b.push_byte(0); b.push_byte(66); b.push_byte(67)
    let nul_s = Str.from_bytes(b)
    assert nul_s.is_inline()
    assert nul_s.len() == 4
    assert nul_s.byte_at(0) == 65
    assert nul_s.byte_at(1) == 0
    assert nul_s.byte_at(2) == 66
    assert nul_s.byte_at(3) == 67

    // Zero-copy StrSlice operations
    let raw = "  hello world  "
    let tv = str.trim_view(raw)
    assert tv.len() == 11
    assert tv.eq_str("hello world")
    assert tv.starts_with("hello")
    assert tv.ends_with("world")
    assert tv.find("wor") == 6
    let sub = tv[6..11]
    assert sub.eq_str("world")

    // Range slicing syntax on `str` and `Bytes`
    let g = "abcdef"
    assert str.eq(g[1..4], "bcd")
    assert str.eq(g[1..=4], "bcde")
    let bs = b[0..3]
    assert bs.len() == 3
    assert bs[0] == 65 && bs[1] == 0 && bs[2] == 66
}

test "honest numeric conversions, wrapping, saturating, checked, @overflow(wrap)" {
    let a8: u8 = 200u8
    let a64: i64 = i64.from(a8)
    assert a64 == 200
    let au: usize = usize.from(a8)
    assert au == 200usize

    // Checked narrowing `T.try_from`
    let ok8 = u8.try_from(255)
    assert ok8.is_some()
    assert ok8.unwrap() == 255u8
    let bad8 = u8.try_from(256)
    assert bad8.is_none()
    let bad_neg = u8.try_from(-1)
    assert bad_neg.is_none()
    let ok_i8 = i8.try_from(-128)
    assert ok_i8.is_some()
    assert i8.try_from(128).is_none()

    // Explicit truncate / saturate / bitcast
    let big: i64 = 300
    assert big.truncate[u8]() == 44u8
    assert big.saturate[u8]() == 255u8
    let neg: i64 = -50
    assert neg.saturate[u8]() == 0u8
    let one_f: f64 = 1.0
    let bits: u64 = one_f.bitcast[u64]()
    assert bits == 0x3FF0000000000000u64
    let back: f64 = bits.bitcast[f64]()
    assert back == 1.0

    // Wrapping & saturating arithmetic
    let m: u8 = 250u8
    assert m.wrapping_add(10u8) == 4u8
    assert m.saturating_add(10u8) == 255u8
    let z: u8 = 5u8
    assert z.saturating_sub(20u8) == 0u8

    let imax: i64 = 9223372036854775807
    assert imax.wrapping_add(1) == -9223372036854775808
    assert imax.saturating_add(10) == 9223372036854775807
    assert imax.checked_add(1).is_none()
    assert imax.checked_add(0).unwrap() == imax
    let small: i64 = 40
    assert small.checked_mul(10).unwrap() == 400
    assert imax.checked_mul(2).is_none()

    // @overflow(wrap) scoped block
    let wrapped = @overflow(wrap) {
        imax + 1
    }
    assert wrapped == -9223372036854775808
}

test "std.ops algebraic operator overloading" {
    var a = Vec2 { x: 3, y: 4 }
    let b = Vec2 { x: 1, y: 2 }
    let c = a + b
    assert c.x == 4 && c.y == 6
    let d = a - b
    assert d.x == 2 && d.y == 2
    let p = a * b
    assert p.x == 3 && p.y == 8
    let n = -a
    assert n.x == -3 && n.y == -4
    assert a == Vec2 { x: 3, y: 4 }
    assert a != b
    assert b < a
    assert a > b
    assert a <= Vec2 { x: 3, y: 4 }
    assert a[0] == 3 && a[1] == 4
    a += b
    assert a == Vec2 { x: 4, y: 6 }
}

test "lazy std.iter pipelines and for x in it protocol" {
    var v = Vec[i64].new()
    v.push(1); v.push(2); v.push(3); v.push(4); v.push(5); v.push(6)

    let total = iter.from_vec(v)
        .filter(|x| x % 2 == 0)
        .map(|x| x * 10)
        .fold(0, |acc, x| acc + x)
    assert total == 120

    let taken = iter.range(1, 100)
        .skip(4)
        .take_n(5)
        .collect()
    assert taken.len() == 5
    assert taken[0] == 5 && taken[4] == 9

    // Direct `for x in it` iteration over lazy pipeline!
    var sum: i64 = 0
    for ep in iter.from_vec(v).enumerate() {
        sum += ep.idx * ep.item
    }
    // 0*1 + 1*2 + 2*3 + 3*4 + 4*5 + 5*6 = 0+2+6+12+20+30 = 70
    assert sum == 70

    let zipped = iter.range(1, 4).zip[i64](iter.range(10, 14)).collect()
    assert zipped.len() == 3
    assert zipped[0].first == 1 && zipped[0].second == 10
    assert zipped[2].first == 3 && zipped[2].second == 12
}

test "insertion-order-preserving IndexMap and IndexSet" {
    var m = IndexMap[str, i64].new()
    m.insert("zeta", 10)
    m.insert("alpha", 20)
    m.insert("mid", 30)
    m.insert("alpha", 25) // updates in place without moving index!

    assert m.len() == 3
    assert m.get_index("zeta") == 0
    assert m.get_index("alpha") == 1
    assert m.get_index("mid") == 2
    assert m.get("alpha").unwrap() == 25
    assert str.eq(m.key_at(0), "zeta")
    assert str.eq(m.key_at(1), "alpha")
    assert m.val_at(2) == 30

    let rem = m.shift_remove("alpha")
    assert rem.unwrap() == 25
    assert m.len() == 2
    assert str.eq(m.key_at(0), "zeta")
    assert str.eq(m.key_at(1), "mid")

    var s = IndexSet[i64].new()
    assert s.insert(30)
    assert s.insert(10)
    assert !s.insert(30)
    assert s.insert(20)
    assert s.len() == 3
    assert s.at(0) == 30 && s.at(1) == 10 && s.at(2) == 20
}
