// tests/numerics_contracts_tests.grace — Exhaustive tests for unsigned const/comptime eval,
// u64 formatting/parsing/printing, u64<->f64/f32 casts, INT_MIN/-1 safety, --checked-arith
// narrowing & shift traps, f32 precision, and ensures/refined-type runtime traps.

use std.str
use std.math
use std.fs
use std.sys
use std.web

// ===========================================================================
// 1. Unsigned & Narrow `const` / `comptime` Evaluation
// ===========================================================================

const U64_MAX_C: u64 = 0xFFFFFFFFFFFFFFFFu64
const U64_HALF_C: u64 = 0xFFFFFFFFFFFFFFFFu64 / 2u64
const U64_GT_C: bool = 0xFFFFFFFFFFFFFFFFu64 > 1u64
const U64_LT_C: bool = 1u64 < 0xFFFFFFFFFFFFFFFFu64
const U64_GE_C: bool = 0x8000000000000000u64 >= 0x7FFFFFFFFFFFFFFFu64
const U64_LE_FALSE_C: bool = 0xFFFFFFFFFFFFFFFFu64 <= 1u64
const U64_REM_C: u64 = 0xFFFFFFFFFFFFFFFFu64 % 10u64
const U64_SHR_C: u64 = 0x8000000000000000u64 >> 1
const U64_FROM_CONST_C: u64 = U64_MAX_C / 2

const NARROW_U8_ADD: u8 = 255u8 + 1u8
const NARROW_U8_SUB: u8 = 0u8 - 1u8
const NARROW_U8_MID: u8 = (250u8 + 10u8) / 2u8
const NARROW_I8_ADD: i8 = 127i8 + 1i8
const NARROW_U16_ADD: u16 = 65535u16 + 1u16
const NARROW_I16_ADD: i16 = 32767i16 + 1i16
const NARROW_U32_ADD: u32 = 0xFFFFFFFFu32 + 1u32
const NARROW_I32_ADD: i32 = 0x7FFFFFFFi32 + 1i32

const CAST_U64_TO_F64_C: f64 = 0xFFFFFFFFFFFFFFFFu64 as f64
const CAST_F64_TO_U64_C: u64 = 10000000000000000000.0 as u64

const DIV_I64_MIN_WRAP_C: i64 = (-9223372036854775807 - 1) / -1
const MOD_I64_MIN_WRAP_C: i64 = (-9223372036854775807 - 1) % -1

comptime fn ct_u64_div_shr(x: u64) -> u64 {
    var v: u64 = x
    v /= 2
    v >>= 1
    v
}

const CT_U64_FN_C: u64 = ct_u64_div_shr(0xFFFFFFFFFFFFFFFFu64)
const CT_U64_BLK_C: u64 = comptime {
    var a: u64 = 0x8000000000000000u64
    var b: u64 = 0
    if a > 1u64 {
        b = a / 4u64
    }
    b
}

// ===========================================================================
// Helpers (prevent constant folding where runtime paths must be tested)
// ===========================================================================

@noinline
fn id_i64(x: i64) -> i64 { x }

@noinline
fn id_u64(x: u64) -> u64 { x }

@noinline
fn id_f64(x: f64) -> f64 { x }

@noinline
fn id_f32(x: f32) -> f32 { x }

@noinline
fn id_i8(x: i8) -> i8 { x }

@noinline
fn id_i16(x: i16) -> i16 { x }

@noinline
fn id_i32(x: i32) -> i32 { x }

@noinline
fn add_f32(a: f32, b: f32) -> f32 { a + b }

@noinline
fn add_mut_f32(mut a: f32, b: f32) {
    a += b
}

// Contracts & refined helpers
fn abs_ens(x: i64) -> i64
    ensures result >= 0
{
    if x < 0 { return 0 - x }
    x
}

fn clamp_ens(x: i64, lo: i64, hi: i64) -> i64
    requires lo <= hi
    ensures result >= lo
    ensures result <= hi
{
    if x < lo { return lo }
    if x > hi { return hi }
    x
}

fn ens_with_inner_closure(x: i64) -> i64
    ensures result >= 10
{
    // Inner closure returns a value < 10; must not trigger outer function's ensures!
    let f = |v: i64| v - 100
    let low = f(5)
    x - low
}

fn tail_countdown_ens(n: i64, acc: i64) -> i64
    ensures result >= 0
{
    if n <= 0 { return acc }
    become tail_countdown_ens(n - 1, acc + n)
}

fn half_pos_refined(n: { x: i64 | x > 0 }) -> { r: i64 | r >= 0 } {
    n / 2
}

fn idx_bounded_refined(n: i64, idx: { i: i64 | i >= 0 && i < n }) -> i64 {
    idx
}

// Subprocess test helpers
fn build_and_run(grace_bin: str, tag: str, src: str, opt: str, checked: bool) -> i64 with fs.Read + fs.Write {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_num_", str.concat(tag, ".grace")))
    let opath = fs.path_join(sys.temp_dir(), str.concat("grace_num_", tag))
    let _ = fs.write_text(fpath, src)
    var argv = StrVec.with_capacity(8)
    argv.push(grace_bin)
    argv.push("build")
    argv.push(fpath)
    argv.push(opt)
    if checked { argv.push("--checked-arith") }
    argv.push("-o")
    argv.push(opath)
    let brc = sys.exec_capture(argv)
    let _ = fs.remove(fpath)
    if brc != 0 {
        let _ = fs.remove(opath)
        return -999
    }
    var rargv = StrVec.with_capacity(1)
    rargv.push(opath)
    let rrc = sys.exec_capture(rargv)
    let _ = fs.remove(opath)
    rrc
}

fn build_run_must_trap(grace_bin: str, tag: str, src: str, opt: str, checked: bool, expected_trap: str) -> bool with fs.Read + fs.Write {
    let rrc = build_and_run(grace_bin, tag, src, opt, checked)
    let err = sys.last_stderr()
    rrc != 0 && rrc != -999 && str.contains(err, expected_trap)
}

// ===========================================================================
// Tests
// ===========================================================================

test "1. unsigned and narrow const / comptime evaluation" {
    assert(U64_HALF_C == 9223372036854775807u64, "u64 const div")
    assert(U64_GT_C, "u64 const >")
    assert(U64_LT_C, "u64 const <")
    assert(U64_GE_C, "u64 const >=")
    assert(!U64_LE_FALSE_C, "u64 const <=")
    assert(U64_REM_C == 5u64, "u64 const rem")
    assert(U64_SHR_C == 4611686018427387904u64, "u64 const lshr")
    assert(U64_FROM_CONST_C == 9223372036854775807u64, "u64 const derived div")

    assert((NARROW_U8_ADD as i64) == 0, "u8 const add wrap")
    assert((NARROW_U8_SUB as i64) == 255, "u8 const sub wrap")
    assert((NARROW_U8_MID as i64) == 2, "u8 const intermediate wrap")
    assert((NARROW_I8_ADD as i64) == -128, "i8 const add wrap")
    assert((NARROW_U16_ADD as i64) == 0, "u16 const add wrap")
    assert((NARROW_I16_ADD as i64) == -32768, "i16 const add wrap")
    assert((NARROW_U32_ADD as i64) == 0, "u32 const add wrap")
    assert((NARROW_I32_ADD as i64) == -2147483648, "i32 const add wrap")

    assert(CAST_U64_TO_F64_C > 1.84e19 && CAST_U64_TO_F64_C < 1.85e19 && math.f64_to_bits(CAST_U64_TO_F64_C) == math.f64_to_bits(18446744073709551616.0), "const u64->f64")
    assert(CAST_F64_TO_U64_C == 10000000000000000000u64, "const f64->u64")
    assert(DIV_I64_MIN_WRAP_C == (-9223372036854775807 - 1), "const i64::MIN / -1 wraps")
    assert(MOD_I64_MIN_WRAP_C == 0, "const i64::MIN % -1 == 0")

    assert(CT_U64_FN_C == 4611686018427387903u64, "comptime fn u64 div+shr")
    assert(CT_U64_BLK_C == 2305843009213693952u64, "comptime block u64 cmp+div")

    // Inline comptime expression inside function
    let inline_u64: u64 = comptime { 0xFFFFFFFFFFFFFFFFu64 / 2u64 }
    assert(inline_u64 == 9223372036854775807u64, "inline comptime u64")
    let inline_cmp: bool = comptime { 0xFFFFFFFFFFFFFFFFu64 > 1u64 }
    assert(inline_cmp, "inline comptime u64 cmp")
}

test "2. u64 formatting, interpolation, StringBuilder, HTML/UI views, and std.str parsing" {
    assert(str.eq(str.from_u64(0u64), "0"), "from_u64(0)")
    assert(str.eq(str.from_u64(7u64), "7"), "from_u64(7)")
    assert(str.eq(str.from_u64(42u64), "42"), "from_u64(42)")
    assert(str.eq(str.from_u64(9223372036854775807u64), "9223372036854775807"), "from_u64(i64::MAX)")
    assert(str.eq(str.from_u64(0x8000000000000000u64), "9223372036854775808"), "from_u64(2^63)")
    assert(str.eq(str.from_u64(9999999999999999999u64), "9999999999999999999"), "from_u64(19 nines)")
    assert(str.eq(str.from_u64(10000000000000000000u64), "10000000000000000000"), "from_u64(1e19)")
    assert(str.eq(str.from_u64(0xFFFFFFFFFFFFFFFFu64), "18446744073709551615"), "from_u64(u64::MAX)")

    let umax: u64 = id_u64(0xFFFFFFFFFFFFFFFFu64)
    let uhi: u64 = id_u64(0x8000000000000000u64)
    assert(str.eq("${umax}", "18446744073709551615"), "interp u64::MAX")
    assert(str.eq("hi=${uhi}", "hi=9223372036854775808"), "interp 2^63")

    var sb = StringBuilder.new()
    sb.push_str("u=")
    sb.push_u64(umax)
    sb.push_str(",")
    sb.push_u64(uhi)
    assert(str.eq(sb.finish(), "u=18446744073709551615,9223372036854775808"), "StringBuilder.push_u64")

    // HTML view (both dynamic and static literal u64)
    let h_dyn = html { span(data-v: umax) { {umax} } }
    assert(str.contains(h_dyn, "data-v=\"18446744073709551615\""), "html dyn u64 attr")
    assert(str.contains(h_dyn, ">18446744073709551615<"), "html dyn u64 text")
    let h_lit = html { span { {0xFFFFFFFFFFFFFFFFu64} } }
    assert(str.eq(h_lit, "<span>18446744073709551615</span>"), "html static lit u64")

    // UI view with u64 prop & text child
    let u_node = ui { span(val: umax) { {umax} } }
    assert(str.eq(u_node.prop("val"), "18446744073709551615"), "ui u64 prop")
    assert(str.contains(u_node.to_html(), "18446744073709551615"), "ui u64 child text")

    // std.str.parse_u64_or / parse_u64 / method forms
    assert(str.parse_u64_or("0", 99u64) == 0u64, "parse_u64_or 0")
    assert(str.parse_u64_or("  +42  ", 99u64) == 42u64, "parse_u64_or +42")
    assert(str.parse_u64_or("9223372036854775807", 99u64) == 9223372036854775807u64, "parse_u64_or i64::MAX")
    assert(str.parse_u64_or("9223372036854775808", 99u64) == 0x8000000000000000u64, "parse_u64_or 2^63")
    assert(str.parse_u64_or("18446744073709551615", 99u64) == 0xFFFFFFFFFFFFFFFFu64, "parse_u64_or u64::MAX")
    assert(str.parse_u64_or("0000000018446744073709551615", 99u64) == 0xFFFFFFFFFFFFFFFFu64, "parse_u64_or leading zeros")
    assert(str.parse_u64_or("18446744073709551616", 99u64) == 99u64, "parse_u64_or overflow +1")
    assert(str.parse_u64_or("18446744073709551620", 99u64) == 99u64, "parse_u64_or overflow +5")
    assert(str.parse_u64_or("184467440737095516150", 99u64) == 99u64, "parse_u64_or overflow 21 digits")
    assert(str.parse_u64_or("99999999999999999999", 99u64) == 99u64, "parse_u64_or overflow 20 nines")
    assert(str.parse_u64_or("-0", 99u64) == 99u64, "parse_u64_or reject -0")
    assert(str.parse_u64_or("-1", 99u64) == 99u64, "parse_u64_or reject -1")
    assert(str.parse_u64_or("-18446744073709551615", 99u64) == 99u64, "parse_u64_or reject -max")
    assert(str.parse_u64_or("+-1", 99u64) == 99u64, "parse_u64_or reject +-1")
    assert(str.parse_u64_or("", 99u64) == 99u64, "parse_u64_or reject empty")
    assert(str.parse_u64_or("   ", 99u64) == 99u64, "parse_u64_or reject ws")
    assert(str.parse_u64_or("+", 99u64) == 99u64, "parse_u64_or reject +")
    assert(str.parse_u64_or("123abc", 99u64) == 99u64, "parse_u64_or reject trailing")
    assert(str.parse_u64_or("12 34", 99u64) == 99u64, "parse_u64_or reject space sep")
    assert(str.parse_u64("18446744073709551615") == 0xFFFFFFFFFFFFFFFFu64, "parse_u64 max")
    assert(str.parse_u64("-5") == 0u64, "parse_u64 invalid returns 0")
    assert(str.parse_u64("18446744073709551616") == 0u64, "parse_u64 overflow returns 0")
    assert("18446744073709551615".parse_u64_or(7u64) == 0xFFFFFFFFFFFFFFFFu64, "method parse_u64_or")
    assert("18446744073709551615".parse_u64() == 0xFFFFFFFFFFFFFFFFu64, "method parse_u64")
}

test "3. u64 <-> f64 and f32 casts" {
    let umax: u64 = id_u64(0xFFFFFFFFFFFFFFFFu64)
    let u2_63: u64 = id_u64(0x8000000000000000u64)
    let u1e19: u64 = id_u64(10000000000000000000u64)
    let usmall: u64 = id_u64(123456u64)

    let f_max: f64 = umax as f64
    assert(f_max > 0.0, "u64::MAX as f64 is positive")
    assert(math.f64_to_bits(f_max) == math.f64_to_bits(18446744073709551616.0), "u64::MAX as f64 == 2^64")
    assert((u2_63 as f64) == 9223372036854775808.0, "2^63 as f64 exact")
    assert((u1e19 as f64) == 10000000000000000000.0, "1e19 as f64 exact")
    assert((usmall as f64) == 123456.0, "small u64 as f64")

    // Exact IEEE-754 round-to-nearest-even around 2^63 (ULP = 2048)
    let tie_even: u64 = id_u64(0x8000000000000400u64)  // 2^63 + 1024 -> rounds to even (2^63)
    let above_tie: u64 = id_u64(0x8000000000000401u64) // 2^63 + 1025 -> sticky bit 1 -> rounds up (2^63 + 2048)
    let tie_odd: u64 = id_u64(0x8000000000000C00u64)   // 2^63 + 3072 -> rounds to even (2^63 + 4096)
    assert((tie_even as f64) == 9223372036854775808.0, "u64->f64 tie to even down")
    assert((above_tie as f64) == 9223372036854777856.0, "u64->f64 sticky bit rounds up")
    assert((tie_odd as f64) == 9223372036854779904.0, "u64->f64 tie to even up")

    // u64 -> f32
    let f32_max: f32 = umax as f32
    assert((f32_max as f64) == 18446744073709551616.0, "u64::MAX as f32 == 2^64")

    // f64 -> u64
    assert((id_f64(10000000000000000000.0) as u64) == 10000000000000000000u64, "1e19 as u64")
    assert((id_f64(9223372036854775808.0) as u64) == 0x8000000000000000u64, "2^63 as u64")
    assert((id_f64(18446744073709549568.0) as u64) == 18446744073709549568u64, "max f64 < 2^64 as u64")
    assert((id_f64(42.9) as u64) == 42u64, "42.9 as u64")
    assert((id_f64(0.0) as u64) == 0u64, "0.0 as u64")

    // f32 -> u64
    let f32_2_63: f32 = id_f32(9223372036854775808.0 as f32)
    assert((f32_2_63 as u64) == 0x8000000000000000u64, "f32 2^63 as u64")
    let f32_1e19: f32 = id_f32(1.0e19 as f32)
    assert((f32_1e19 as u64) > 9999999000000000000u64, "f32 1e19 as u64 positive > 2^63")
}

test "4. i64::MIN / -1 and narrow signed MIN / -1 wrapping without SIGFPE" {
    let imin: i64 = id_i64(-9223372036854775807 - 1)
    let neg1: i64 = id_i64(-1)
    assert((imin / neg1) == imin, "i64::MIN / -1 wraps")
    assert((imin % neg1) == 0, "i64::MIN % -1 == 0")
    assert((imin / -1) == imin, "i64::MIN / const -1 wraps")
    assert((imin % -1) == 0, "i64::MIN % const -1 == 0")
    var mv: i64 = imin
    mv /= neg1
    assert(mv == imin, "i64::MIN /= -1 wraps")
    mv = imin
    mv %= neg1
    assert(mv == 0, "i64::MIN %= -1 == 0")
    assert((id_i64(-100) / neg1) == 100, "normal / -1")
    assert((id_i64(-100) % neg1) == 0, "normal % -1")
    assert((imin / 2) == -4611686018427387904, "i64::MIN / 2")

    // Narrow signed MIN / -1 and MIN % -1
    let i8_min: i8 = id_i8(-128i8)
    let i8_n1: i8 = id_i8(-1i8)
    assert(((i8_min / i8_n1) as i64) == -128, "i8::MIN / -1 wraps")
    assert(((i8_min % i8_n1) as i64) == 0, "i8::MIN % -1 == 0")

    let i16_min: i16 = id_i16(-32768i16)
    let i16_n1: i16 = id_i16(-1i16)
    assert(((i16_min / i16_n1) as i64) == -32768, "i16::MIN / -1 wraps")
    assert(((i16_min % i16_n1) as i64) == 0, "i16::MIN % -1 == 0")

    let i32_min: i32 = id_i32(-2147483648i32)
    let i32_n1: i32 = id_i32(-1i32)
    assert(((i32_min / i32_n1) as i64) == -2147483648, "i32::MIN / -1 wraps")
    assert(((i32_min % i32_n1) as i64) == 0, "i32::MIN % -1 == 0")
}

test "5. f32 arithmetic precision (add, sub, mul, div, neg, vars, params)" {
    // Direct cast expressions
    assert(((1.0 as f32) + (1e-8 as f32)) == (1.0 as f32), "f32 1.0 + 1e-8 == 1.0")
    assert(((1.0 as f32) - (1e-8 as f32)) == (1.0 as f32), "f32 1.0 - 1e-8 == 1.0")
    // Verify f64 keeps 64-bit precision for contrast
    assert((id_f64(1.0) + id_f64(1e-8)) != id_f64(1.0), "f64 1.0 + 1e-8 != 1.0")

    // Typed f32 local variables
    let a: f32 = id_f32(1.0 as f32)
    let eps: f32 = id_f32(1e-8 as f32)
    let sum = a + eps
    assert(sum == a, "f32 local var add rounds to f32")
    assert((a - eps) == a, "f32 local var sub rounds to f32")

    // Unary negation preserves MT_F32
    let neg_a = -a
    assert((neg_a - eps) == neg_a, "f32 unary neg preserves f32 precision")

    // f32 overflow to +Inf (1e38 * 10 > FLT_MAX 3.4e38, whereas in f64 it would be finite 1e39)
    let big: f32 = id_f32(1.0e38 as f32)
    let ten: f32 = id_f32(10.0 as f32)
    let prod = big * ten
    assert(prod > id_f32(3.4e38 as f32) && prod == prod + prod, "f32 mul overflows to +Inf")

    // f32 division rounds to exact single-precision bit pattern (1.0f32 / 3.0f32 == 0x3EAAAAAB)
    let three: f32 = id_f32(3.0 as f32)
    let third = a / three
    assert(math.f32_to_bits(third) == 0x3EAAAAAB, "f32 1.0/3.0 exact IEEE-754 bits")

    // Function parameters & mut f32 parameters
    assert(add_f32(1.0 as f32, 1e-8 as f32) == (1.0 as f32), "f32 fn params add")
    var m32: f32 = 1.0 as f32
    add_mut_f32(mut m32, 1e-8 as f32)
    assert(m32 == (1.0 as f32), "mut f32 param add")
}

test "6. passing ensures postconditions and refined types" {
    assert(abs_ens(-7) == 7, "abs_ens(-7)")
    assert(abs_ens(5) == 5, "abs_ens(5)")
    assert(abs_ens(0) == 0, "abs_ens(0)")
    assert(clamp_ens(15, 0, 10) == 10, "clamp_ens high")
    assert(clamp_ens(-3, 0, 10) == 0, "clamp_ens low")
    assert(clamp_ens(4, 0, 10) == 4, "clamp_ens mid")
    assert(ens_with_inner_closure(10) == 105, "ensures ignores inner closure return")
    assert(tail_countdown_ens(10, 0) == 55, "become with ensures")

    let p: { v: i64 | v > 0 } = id_i64(42)
    assert(p == 42, "refined let passes")
    var q: { v: i64 | v >= 0 && v < 100 } = id_i64(10)
    q = id_i64(50)
    assert(q == 50, "refined var & reassign passes")
    assert(half_pos_refined(id_i64(9)) == 4, "refined param & return passes")
    assert(idx_bounded_refined(10, id_i64(3)) == 3, "refined param referencing earlier param")
}

test "7. subprocess verification: u64 print, --checked-arith traps, ensures & refined traps" {
    let gbin = sys.env("GRACE_TEST_BIN")
    if str.len(gbin) == 0 { return }

    // 7a. u64 println / print / eprintln / eprint / interpolation stdout & stderr
    let u64_print_src = "pub fn main() -> i64 {\n" +
        "    let x: u64 = 0xFFFFFFFFFFFFFFFFu64\n" +
        "    println(x)\n" +
        "    println(\"$${x}\")\n" +
        "    print(x)\n" +
        "    println(\"\")\n" +
        "    eprintln(x)\n" +
        "    0\n" +
        "}\n"
    let prc = build_and_run(gbin, "u64_print", u64_print_src, "-O0", false)
    assert(prc == 0, "u64 print program exited 0")
    assert(str.eq(sys.last_stdout(), "18446744073709551615\n18446744073709551615\n18446744073709551615\n"), "u64 stdout exact")
    assert(str.eq(sys.last_stderr(), "18446744073709551615\n"), "u64 stderr exact")

    // 7b. i64::MIN / -1 and % -1 and narrow signed MIN / -1 under --checked-arith (-O0 and -O2)
    assert(build_run_must_trap(gbin, "div_i64_min_o0",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { let a = id(-9223372036854775807 - 1); let b = id(-1); println(a / b); 0 }",
        "-O0", true, "overflow"), "i64::MIN / -1 traps overflow (-O0)")
    assert(build_run_must_trap(gbin, "div_i64_min_o2",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { let a = id(-9223372036854775807 - 1); let b = id(-1); println(a / b); 0 }",
        "-O2", true, "overflow"), "i64::MIN / -1 traps overflow (-O2)")
    assert(build_run_must_trap(gbin, "mod_i64_min",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { let a = id(-9223372036854775807 - 1); let b = id(-1); println(a % b); 0 }",
        "-O0", true, "overflow"), "i64::MIN % -1 traps overflow")
    assert(build_run_must_trap(gbin, "div_i8_min",
        "@noinline fn id8(x: i8) -> i8 { x }\npub fn main() -> i64 { let a: i8 = id8(-128i8); let b: i8 = id8(-1i8); let c: i8 = a / b; println(c as i64); 0 }",
        "-O0", true, "overflow"), "i8::MIN / -1 traps overflow")
    assert(build_run_must_trap(gbin, "div_i32_min",
        "@noinline fn id32(x: i32) -> i32 { x }\npub fn main() -> i64 { let a: i32 = id32(-2147483648i32); let b: i32 = id32(-1i32); let c: i32 = a / b; println(c as i64); 0 }",
        "-O0", true, "overflow"), "i32::MIN / -1 traps overflow")

    // 7c. --checked-arith runtime narrowing traps (let, var, assign, field assign, param, return) vs explicit `as` cast
    // (Use @noinline id() so compile-time literal range checking allows runtime trap testing.)
    assert(build_run_must_trap(gbin, "narrow_let",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { let x: u8 = id(256); println(x as i64); 0 }",
        "-O0", true, "overflow"), "checked narrow let u8 traps")
    assert(build_run_must_trap(gbin, "narrow_let_neg",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { let x: u8 = id(-1); println(x as i64); 0 }",
        "-O0", true, "overflow"), "checked narrow let u8 negative traps")
    assert(build_run_must_trap(gbin, "narrow_var",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { var x: i8 = id(128); println(x as i64); 0 }",
        "-O0", true, "overflow"), "checked narrow var i8 traps")
    assert(build_run_must_trap(gbin, "narrow_assign",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { var x: u8 = 1; x = id(300); println(x as i64); 0 }",
        "-O0", true, "overflow"), "checked narrow assign traps")
    assert(build_run_must_trap(gbin, "narrow_field",
        "@noinline fn id(x: i64) -> i64 { x }\nstruct S { b: u8 }\npub fn main() -> i64 { var s = S { b: 1 }; s.b = id(300); println(s.b as i64); 0 }",
        "-O0", true, "overflow"), "checked narrow field assign traps")
    assert(build_run_must_trap(gbin, "narrow_param",
        "@noinline fn id(x: i64) -> i64 { x }\nfn take_u8(x: u8) -> i64 { x as i64 }\npub fn main() -> i64 { println(take_u8(id(256))); 0 }",
        "-O0", true, "overflow"), "checked narrow param traps")
    assert(build_run_must_trap(gbin, "narrow_ret",
        "fn ret_u8(x: i64) -> u8 { x }\npub fn main() -> i64 { println(ret_u8(257) as i64); 0 }",
        "-O0", true, "overflow"), "checked narrow return traps")

    // Explicit `as u8` casts MUST keep wrapping even under --checked-arith!
    let cast_ok_src = "fn take_u8(x: u8) -> i64 { x as i64 }\n" +
        "fn ret_u8(x: i64) -> u8 { x as u8 }\n" +
        "pub fn main() -> i64 {\n" +
        "    let a: u8 = 300 as u8\n" +
        "    var b: u8 = 0\n" +
        "    b = 300 as u8\n" +
        "    let c = take_u8(256 as u8)\n" +
        "    let d = ret_u8(257) as i64\n" +
        "    assert((a as i64) == 44 && (b as i64) == 44 && c == 0 && d == 1)\n" +
        "    0\n" +
        "}\n"
    assert(build_and_run(gbin, "narrow_cast_ok", cast_ok_src, "-O0", true) == 0, "explicit cast wraps under --checked-arith")

    // 7d. --checked-arith shift overflow traps (<<, >>, <<=, >>=, negative, narrow widths)
    assert(build_run_must_trap(gbin, "shl_64",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { println(id(1) << id(64)); 0 }",
        "-O0", true, "shift overflow"), "1 << 64 traps shift overflow")
    assert(build_run_must_trap(gbin, "shl_neg1",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { println(id(1) << id(-1)); 0 }",
        "-O0", true, "shift overflow"), "1 << -1 traps shift overflow")
    assert(build_run_must_trap(gbin, "shr_64",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { println(id(1) >> id(64)); 0 }",
        "-O0", true, "shift overflow"), "1 >> 64 traps shift overflow")
    assert(build_run_must_trap(gbin, "shl_assign_64",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { var x: i64 = 1; x <<= id(64); println(x); 0 }",
        "-O0", true, "shift overflow"), "x <<= 64 traps shift overflow")
    assert(build_run_must_trap(gbin, "shr_assign_neg",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { var x: i64 = 1; x >>= id(-1); println(x); 0 }",
        "-O0", true, "shift overflow"), "x >>= -1 traps shift overflow")
    assert(build_run_must_trap(gbin, "shl_u8_8",
        "pub fn main() -> i64 { let a: u8 = 1; let b: u8 = a << 8; println(b as i64); 0 }",
        "-O0", true, "shift overflow"), "u8 << 8 traps shift overflow")
    assert(build_run_must_trap(gbin, "shr_u32_32",
        "pub fn main() -> i64 { let a: u32 = 1; let b: u32 = a >> 32; println(b as i64); 0 }",
        "-O0", true, "shift overflow"), "u32 >> 32 traps shift overflow")

    let valid_shift_src = "pub fn main() -> i64 {\n" +
        "    let a: i64 = 1 << 63\n" +
        "    let b: u8 = (1 as u8) << 7\n" +
        "    let c: u32 = (1 as u32) << 31\n" +
        "    assert(a < 0 && (b as i64) == 128 && (c as i64) == 2147483648)\n" +
        "    0\n" +
        "}\n"
    assert(build_and_run(gbin, "shift_valid_ok", valid_shift_src, "-O0", true) == 0, "valid shifts pass under --checked-arith")

    // 7e. `ensures` postcondition traps (tail return, explicit return, multiple ensures)
    assert(build_run_must_trap(gbin, "ens_tail_trap",
        "fn bad(x: i64) -> i64 ensures result >= 0 { x }\npub fn main() -> i64 { println(bad(-1)); 0 }",
        "-O0", false, "postcondition_failed"), "ensures tail return traps")
    assert(build_run_must_trap(gbin, "ens_ret_trap",
        "fn bad(x: i64) -> i64 ensures result >= 0 { if x < 0 { return x }; x }\npub fn main() -> i64 { println(bad(-5)); 0 }",
        "-O0", false, "postcondition_failed"), "ensures explicit return traps")
    assert(build_run_must_trap(gbin, "ens_second_trap",
        "fn bad(x: i64) -> i64 ensures result >= 0 ensures result <= 10 { x }\npub fn main() -> i64 { println(bad(11)); 0 }",
        "-O0", false, "postcondition_failed"), "second ensures clause traps")

    // 7f. Refined type `{ v: T | pred }` runtime traps (let, var, reassign, param, return)
    // (Use @noinline id() so compile-time static refinement checking defers to runtime trap.)
    assert(build_run_must_trap(gbin, "ref_let_trap",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { let x: { v: i64 | v > 0 } = id(0); println(x); 0 }",
        "-O0", false, "refinement_failed"), "refined let traps")
    assert(build_run_must_trap(gbin, "ref_var_trap",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { var x: { v: i64 | v >= 10 } = id(5); println(x); 0 }",
        "-O0", false, "refinement_failed"), "refined var traps")
    assert(build_run_must_trap(gbin, "ref_assign_trap",
        "@noinline fn id(x: i64) -> i64 { x }\npub fn main() -> i64 { var x: { v: i64 | v > 0 } = 5; x = id(-1); println(x); 0 }",
        "-O0", false, "refinement_failed"), "refined var reassign traps")
    assert(build_run_must_trap(gbin, "ref_param_trap",
        "@noinline fn id(x: i64) -> i64 { x }\nfn f(x: { v: i64 | v > 0 }) -> i64 { x }\npub fn main() -> i64 { println(f(id(-3))); 0 }",
        "-O0", false, "refinement_failed"), "refined param traps")
    assert(build_run_must_trap(gbin, "ref_ret_trap",
        "@noinline fn id(x: i64) -> i64 { x }\nfn f(x: i64) -> { r: i64 | r > 0 } { x }\npub fn main() -> i64 { println(f(id(0))); 0 }",
        "-O0", false, "refinement_failed"), "refined return traps")
}
