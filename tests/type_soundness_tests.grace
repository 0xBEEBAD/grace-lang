// tests/type_soundness_tests.grace — Comprehensive Type Soundness, Exhaustive Match,
// Narrow/Unsigned Literal Ranges, Refined Types (`{ v: T | pred }`), and Static `ensures` Tests.

use std.str
use std.fs
use std.sys

struct Alpha {
    x: i64,
}

struct Beta {
    x: i64,
}

struct Holder {
    a: Alpha,
}

impl Alpha {
    fn make(x: i64) -> Alpha { Alpha { x: x } }
    fn clone_self(self) -> Self { Alpha { x: self.x } }
    fn add_alpha(self, other: Alpha) -> i64 { self.x + other.x }
}

enum Color {
    Red,
    Green,
    Blue,
}

enum Size {
    Small,
    Large,
}

enum Payload {
    Empty,
    Int(i64),
    Str(str),
    Pair(i64, i64),
}

fn take_alpha(a: Alpha) -> i64 { a.x }
fn take_color(c: Color) -> i64 {
    match c {
        Color.Red => 1,
        Color.Green => 2,
        Color.Blue => 3,
    }
}
fn color_or_pat(c: Color) -> i64 {
    match c {
        Color.Red | Color.Green => 10,
        Color.Blue => 20,
    }
}
fn color_catch_all(c: Color) -> i64 {
    match c {
        Color.Red => 1,
        _ => 99,
    }
}
fn color_ident_catch_all(c: Color) -> i64 {
    match c {
        Color.Red => 1,
        other => take_color(other),
    }
}
fn color_guarded_then_full(c: Color, flag: bool) -> i64 {
    match c {
        Color.Red if flag => 100,
        Color.Red => 1,
        Color.Green => 2,
        Color.Blue => 3,
    }
}
fn eval_payload(p: Payload) -> i64 {
    match p {
        Payload.Empty => 0,
        Payload.Int(n) => n,
        Payload.Str(s) => str.len(s),
        Payload.Pair(k, v) => k + v,
    }
}

fn take_tup(t: (i64, str)) -> i64 { t.0 + str.len(t.1) }
fn make_tup(n: i64, s: str) -> (i64, str) { (n, s) }
fn take_nested_tup(t: ((i64, str), i64)) -> i64 { (t.0).0 + str.len((t.0).1) + t.1 }

fn take_u8(x: u8) -> i64 { x as i64 }
fn take_pos(p: { v: i64 | v > 0 }) -> i64 { 100 / p }
fn forward_pos(p: { v: i64 | v > 0 }) -> i64 { take_pos(p) }
fn make_pos_branch(x: i64) -> { v: i64 | v > 0 } {
    if x > 0 { x } else { 1 }
}

fn ens_const() -> i64
    ensures result > 0
{
    42
}

fn ens_expr() -> i64
    ensures result > 0
= 7

fn ens_from_req(x: i64) -> i64
    requires x > 0
    ensures result > 0
{
    x
}

fn ens_branch(x: i64) -> i64
    ensures result > 0
{
    if x > 0 { x } else { 1 }
}

fn ens_early(x: i64) -> i64
    ensures result > 0
{
    if x > 0 { return x }
    1
}

fn ens_bool_ok() -> bool
    ensures result
{
    true
}

fn ens_str_len(s: str) -> str
    ensures result.len() >= 0
{
    s
}

fn ens_dynamic(x: i64) -> i64
    ensures result > 0
{
    x
}

fn resolve_test_bin() -> str with fs.Read {
    let env_bin = sys.env("GRACE_TEST_BIN")
    if str.len(env_bin) > 0 { return env_bin }
    if fs.is_file("build/stage2") { return "build/stage2" }
    if fs.is_file("build/grace") { return "build/grace" }
    ""
}

fn check_must_fail(grace_bin: str, tag: str, src: str, expected_code: str) -> bool with fs.Read + fs.Write {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_ts_neg_", str.concat(tag, ".grace")))
    let _ = fs.write_text(fpath, src)
    var argv = StrVec.with_capacity(3)
    argv.push(grace_bin)
    argv.push("check")
    argv.push(fpath)
    let rc = sys.exec_capture(argv)
    let err = sys.last_stderr()
    let _ = fs.remove(fpath)
    rc != 0 && str.contains(err, expected_code)
}

fn check_must_fail_both(grace_bin: str, tag: str, src: str, code1: str, code2: str) -> bool with fs.Read + fs.Write {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_ts_neg_", str.concat(tag, ".grace")))
    let _ = fs.write_text(fpath, src)
    var argv = StrVec.with_capacity(3)
    argv.push(grace_bin)
    argv.push("check")
    argv.push(fpath)
    let rc = sys.exec_capture(argv)
    let err = sys.last_stderr()
    let _ = fs.remove(fpath)
    rc != 0 && str.contains(err, code1) && str.contains(err, code2)
}

fn check_stdout_contains(grace_bin: str, tag: str, src: str, needle: str) -> bool with fs.Read + fs.Write {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_ts_ok_", str.concat(tag, ".grace")))
    let _ = fs.write_text(fpath, src)
    var argv = StrVec.with_capacity(3)
    argv.push(grace_bin)
    argv.push("check")
    argv.push(fpath)
    let rc = sys.exec_capture(argv)
    let out = sys.last_stdout()
    let _ = fs.remove(fpath)
    rc == 0 && str.contains(out, needle)
}

test "positive nominal structs, enums, tuples, exhaustive match, narrow boundaries, refined types, ensures" {
    let a = Alpha.make(10)
    let a2 = a.clone_self()
    assert take_alpha(a) == 10
    assert a.add_alpha(a2) == 20
    var h = Holder { a: a }
    h.a = Alpha { x: 25 }
    assert h.a.x == 25

    assert take_color(Color.Red) == 1
    assert take_color(Color.Green) == 2
    assert take_color(Color.Blue) == 3
    assert color_or_pat(Color.Green) == 10
    assert color_or_pat(Color.Blue) == 20
    assert color_catch_all(Color.Blue) == 99
    assert color_ident_catch_all(Color.Green) == 2
    assert color_guarded_then_full(Color.Red, true) == 100
    assert color_guarded_then_full(Color.Red, false) == 1

    with Arena.new() {
        assert eval_payload(Payload.Empty) == 0
        assert eval_payload(Payload.Int(42)) == 42
        assert eval_payload(Payload.Str("hello")) == 5
        assert eval_payload(Payload.Pair(3, 4)) == 7
    }

    let t: (i64, str) = make_tup(10, "abc")
    assert take_tup(t) == 13
    let (tn, ts) = t
    assert tn == 10 && str.eq(ts, "abc")
    assert take_nested_tup(((5, "hi"), 7)) == 14

    // Exact boundary values for narrow and unsigned integer literals
    let u8_lo: u8 = 0
    let u8_hi: u8 = 255
    let i8_lo: i8 = -128
    let i8_hi: i8 = 127
    let u16_lo: u16 = 0
    let u16_hi: u16 = 65535
    let i16_lo: i16 = -32768
    let i16_hi: i16 = 32767
    let u32_lo: u32 = 0
    let u32_hi: u32 = 4294967295
    let i32_lo: i32 = -2147483648
    let i32_hi: i32 = 2147483647
    let u64_lo: u64 = 0
    let u64_hi: u64 = 0xFFFFFFFFFFFFFFFF
    let cast_u8: u8 = 256 as u8
    assert take_u8(u8_lo) == 0 && take_u8(u8_hi) == 255 && take_u8(cast_u8) == 0
    assert((i8_lo as i64) == -128 && (i8_hi as i64) == 127)
    assert((u16_lo as i64) == 0 && (u16_hi as i64) == 65535)
    assert((i16_lo as i64) == -32768 && (i16_hi as i64) == 32767)
    assert((u32_lo as i64) == 0 && (u32_hi as i64) == 4294967295)
    assert((i32_lo as i64) == -2147483648 && (i32_hi as i64) == 2147483647)
    assert((u64_lo as i64) == 0 && (u64_hi as i64) == -1)

    // Refined types
    let p: { v: i64 | v > 0 } = 5
    let bounded: { v: i64 | v >= 1 && v <= 100 } = 50
    assert take_pos(p) == 20
    assert forward_pos(p) == 20
    assert bounded == 50
    assert make_pos_branch(4) == 4
    assert make_pos_branch(-3) == 1

    // Ensures postconditions
    assert ens_const() == 42
    assert ens_expr() == 7
    assert ens_from_req(9) == 9
    assert ens_branch(5) == 5 && ens_branch(-2) == 1
    assert ens_early(3) == 3 && ens_early(-1) == 1
    assert ens_bool_ok()
    assert str.eq(ens_str_len("ok"), "ok")
    assert ens_dynamic(12) == 12
}

test "negative: nominal struct & enum type checking" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    let defs = "struct A { x: i64 }\nstruct B { x: i64 }\nstruct Wrap { a: A }\nenum Color { Red, Green, Blue }\nenum Size { Small, Large }\nimpl A { fn take_a(self, o: A) {} fn dup(self) -> Self { A { x: self.x } } }\nfn f_a(a: A) {}\nfn f_c(c: Color) {}\nfn f_vec(v: Vec) {}\n"

    assert check_must_fail(gbin, "nom_arg", defs + "fn t() { f_a(B { x: 42 }) }", "type_mismatch")
    assert check_must_fail(gbin, "nom_let", defs + "fn t() { let a: A = B { x: 42 } }", "type_mismatch")
    assert check_must_fail(gbin, "nom_asgn", defs + "fn t() { var a: A = A { x: 1 }; a = B { x: 2 } }", "type_mismatch")
    assert check_must_fail(gbin, "nom_fld_init", defs + "fn t() { let _ = Wrap { a: B { x: 1 } } }", "type_mismatch")
    assert check_must_fail(gbin, "nom_fld_asgn", defs + "fn t() { var w = Wrap { a: A { x: 1 } }; w.a = B { x: 2 } }", "type_mismatch")
    assert check_must_fail(gbin, "nom_ret_tail", defs + "fn t() -> A { B { x: 1 } }", "type_mismatch")
    assert check_must_fail(gbin, "nom_ret_stmt", defs + "fn t() -> A { return B { x: 1 } }", "type_mismatch")
    assert check_must_fail(gbin, "nom_if_branch", defs + "fn t(c: bool) -> A { if c { A { x: 1 } } else { B { x: 2 } } }", "type_mismatch")
    assert check_must_fail(gbin, "nom_enum_enum", defs + "fn t() { f_c(Size.Small) }", "type_mismatch")
    assert check_must_fail(gbin, "nom_enum_struct", defs + "fn t() { f_a(Color.Red) }", "type_mismatch")
    assert check_must_fail(gbin, "nom_struct_enum", defs + "fn t() { f_c(A { x: 1 }) }", "type_mismatch")
    assert check_must_fail(gbin, "nom_bytes_vec", defs + "fn t() { let b = Bytes.new(); f_vec(b) }", "type_mismatch")
    assert check_must_fail(gbin, "nom_vec_struct", defs + "fn t() { let v = Vec.new(); f_a(v) }", "type_mismatch")
    assert check_must_fail(gbin, "nom_tup_struct", defs + "fn t() { f_a((1, 2)) }", "type_mismatch")
    assert check_must_fail(gbin, "nom_impl_arg", defs + "fn t() { let a = A { x: 1 }; a.take_a(B { x: 2 }) }", "type_mismatch")
    assert check_must_fail(gbin, "nom_impl_self", defs + "fn t() { let a = A { x: 1 }; let b: B = a.dup() }", "type_mismatch")
}

test "negative: tuple element & arity type checking" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    let defs = "struct A { x: i64 }\nstruct B { x: i64 }\nfn take_tup(t: (i64, str)) {}\nfn take_nested(t: ((i64, str), A)) {}\n"

    assert check_must_fail(gbin, "tup_arg_swap", defs + "fn t() { take_tup((\"oops\", 123)) }", "type_mismatch")
    assert check_must_fail(gbin, "tup_arg_arity", defs + "fn t() { take_tup((1, \"ok\", true)) }", "type_mismatch")
    assert check_must_fail(gbin, "tup_let", defs + "fn t() { let p: (i64, str) = (\"oops\", 123) }", "type_mismatch")
    assert check_must_fail(gbin, "tup_asgn", defs + "fn t() { var p: (i64, str) = (1, \"ok\"); p = (\"bad\", 2) }", "type_mismatch")
    assert check_must_fail(gbin, "tup_ret", defs + "fn t() -> (i64, str) { (\"oops\", 123) }", "type_mismatch")
    assert check_must_fail(gbin, "tup_nested_elem", defs + "fn t() { take_nested(((\"bad\", 1), A { x: 1 })) }", "type_mismatch")
    assert check_must_fail(gbin, "tup_nested_nom", defs + "fn t() { take_nested(((1, \"ok\"), B { x: 1 })) }", "type_mismatch")
    assert check_must_fail(gbin, "tup_proj", defs + "fn t() { let p = (1, \"hi\"); let x: i64 = p.1 }", "type_mismatch")
    assert check_must_fail(gbin, "tup_destr_ty", defs + "fn t() { let (a, b) = (1, \"hi\"); let x: i64 = b }", "type_mismatch")
    assert check_must_fail(gbin, "tup_destr_ar", defs + "fn t() { let (a, b, c) = (1, \"hi\") }", "type_mismatch")
}

test "negative: enum variant payload type & arity checking" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    let defs = "struct A { x: i64 }\nstruct B { x: i64 }\nenum E { Empty, Int(i64), Str(str), Pair(i64, A) }\n"

    assert check_must_fail(gbin, "var_int_str", defs + "fn t() { let _ = E.Int(\"not an int\") }", "type_mismatch")
    assert check_must_fail(gbin, "var_str_int", defs + "fn t() { let _ = E.Str(123) }", "type_mismatch")
    assert check_must_fail(gbin, "var_pair_nom", defs + "fn t() { let _ = E.Pair(1, B { x: 2 }) }", "type_mismatch")
    assert check_must_fail(gbin, "var_too_many", defs + "fn t() { let _ = E.Int(1, 2) }", "arity_mismatch")
    assert check_must_fail(gbin, "var_too_few", defs + "fn t() { let _ = E.Int() }", "arity_mismatch")
    assert check_must_fail(gbin, "var_bare_payload", defs + "fn t() { let _ = E.Int }", "arity_mismatch")
    assert check_must_fail(gbin, "var_unit_args", defs + "fn t() { let _ = E.Empty(1) }", "arity_mismatch")
    assert check_must_fail(gbin, "var_unqual_ty", defs + "fn t() { let _ = Int(\"not an int\") }", "type_mismatch")
    assert check_must_fail(gbin, "var_unknown_unit", defs + "fn t() { let _ = E.NoSuch }", "unknown_variant")
    assert check_must_fail(gbin, "var_unknown_call", defs + "fn t() { let _ = E.NoSuch(1) }", "unknown_variant")
}

test "negative: exhaustive match checking on enums" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    let defs = "enum Color { Red, Green, Blue }\nenum E { Int(i64), Str(str) }\n"

    assert check_must_fail_both(gbin, "exh_missing_blue", defs + "fn f(c: Color) -> i64 { match c { Color.Red => 1, Color.Green => 2 } }", "non_exhaustive_match", "Color.Blue")
    assert check_must_fail_both(gbin, "exh_short", defs + "fn f(c: Color) -> i64 { match c { .Red => 1 } }", "non_exhaustive_match", "Color.Green")
    assert check_must_fail_both(gbin, "exh_or_missing", defs + "fn f(c: Color) -> i64 { match c { Color.Red | Color.Green => 1 } }", "non_exhaustive_match", "Color.Blue")
    assert check_must_fail_both(gbin, "exh_guarded_var", defs + "fn f(c: Color, b: bool) -> i64 { match c { Color.Red if b => 1, Color.Green => 2, Color.Blue => 3 } }", "non_exhaustive_match", "Color.Red")
    assert check_must_fail(gbin, "exh_guarded_wild", defs + "fn f(c: Color, b: bool) -> i64 { match c { Color.Red => 1, _ if b => 2 } }", "non_exhaustive_match")
    assert check_must_fail_both(gbin, "exh_refutable_sub", defs + "fn f(e: E) -> i64 { match e { E.Int(0) => 1, E.Str(_) => 2 } }", "non_exhaustive_match", "E.Int")
}

test "negative: narrow & unsigned integer literal range checks" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    assert check_must_fail(gbin, "rng_u8_hi", "fn t() { let a: u8 = 256 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_u8_neg", "fn t() { let b: u8 = -1 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_i8_hi", "fn t() { let c: i8 = 128 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_i8_lo", "fn t() { let d: i8 = -129 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_u16_hi", "fn t() { let e: u16 = 70000 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_u16_neg", "fn t() { let e: u16 = -1 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_i16_hi", "fn t() { let e: i16 = 32768 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_i16_lo", "fn t() { let e: i16 = -32769 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_u32_hi", "fn t() { let e: u32 = 4294967296 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_u32_neg", "fn t() { let e: u32 = -1 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_i32_hi", "fn t() { let e: i32 = 2147483648 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_i32_lo", "fn t() { let e: i32 = -2147483649 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_u64_neg", "fn t() { let f: u64 = -1 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_arg_u8", "fn take_u8(x: u8) {}\nfn t() { take_u8(256) }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_arg_neg", "fn take_u8(x: u8) {}\nfn t() { take_u8(-1) }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_fld_u8", "struct S { x: u8 }\nfn t() { let _ = S { x: 300 } }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_ret_u8", "fn f() -> u8 { 256 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_asgn_u8", "fn t() { var x: u8 = 1; x = -5 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_const_u8", "const C: u8 = 256\nfn t() {}", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_tup_u8", "fn t() { let p: (u8, i8) = (256, 0) }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_sfx_u8", "fn t() { let x = 256u8 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_sfx_u64", "fn t() { let x = -1u64 }", "int_literal_overflow")
    assert check_must_fail(gbin, "rng_u16_to_u8", "fn take_u8(x: u8) {}\nfn t() { let x: u16 = 10; take_u8(x) }", "type_mismatch")
    assert check_must_fail(gbin, "rng_i8_to_u8", "fn t() { let x: i8 = -1; let y: u8 = x }", "type_mismatch")
}

test "negative & proof-count: refined types (NK_TY_REFINED)" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    assert check_must_fail(gbin, "ref_let_neg", "fn t() { let p: { v: i64 | v > 0 } = -10 }", "refinement_violated")
    assert check_must_fail(gbin, "ref_let_zero", "fn t() { let p: { v: i64 | v > 0 } = 0 }", "refinement_violated")
    assert check_must_fail(gbin, "ref_let_cvar", "fn t() { let x = -5; let p: { v: i64 | v > 0 } = x }", "refinement_violated")
    assert check_must_fail(gbin, "ref_asgn", "fn t() { var p: { v: i64 | v > 0 } = 5; p = -1 }", "refinement_violated")
    assert check_must_fail(gbin, "ref_call_arg", "fn take_pos(p: { v: i64 | v > 0 }) -> i64 { p }\nfn t() { let _ = take_pos(-99) }", "refinement_violated")
    assert check_must_fail(gbin, "ref_ret_bad", "fn f() -> { v: i64 | v > 0 } { -3 }", "refinement_violated")
    assert check_must_fail(gbin, "ref_ret_if", "fn f(x: i64) -> { v: i64 | v > 0 } { if x > 0 { x } else { 0 } }", "refinement_violated")
    assert check_must_fail(gbin, "ref_range", "fn t() { let p: { v: i64 | v >= 1 && v <= 10 } = 11 }", "refinement_violated")
    assert check_must_fail(gbin, "ref_fld_lit", "struct S { p: { v: i64 | v > 0 } }\nfn t() { let _ = S { p: 0 } }", "refinement_violated")
    assert check_must_fail(gbin, "ref_fld_asgn", "struct S { p: { v: i64 | v > 0 } }\nfn t() { var s = S { p: 1 }; s.p = -2 }", "refinement_violated")
    assert check_must_fail(gbin, "ref_alias", "type Pos = { v: i64 | v > 0 }\nfn t() { let p: Pos = -1 }", "refinement_violated")
    assert check_must_fail(gbin, "ref_nonbool", "fn t() { let p: { v: i64 | v + 1 } = 5 }", "type_mismatch")
    assert check_must_fail(gbin, "ref_undef", "fn t() { let p: { v: i64 | missing > 0 } = 5 }", "undefined_name")

    // Exact DBM refinement proof reporting (no blind g_proved_refines += 1!)
    assert check_stdout_contains(gbin, "ref_uncalled_0", "fn f(p: { v: i64 | v > 0 }) -> i64 { p }\npub fn main() -> i64 { 0 }", "0 refinements")
    assert check_stdout_contains(gbin, "ref_dyn_0", "fn g() -> i64 { 5 }\npub fn main() -> i64 { let p: { v: i64 | v > 0 } = g(); println(p); 0 }", "0 refinements")
    assert check_stdout_contains(gbin, "ref_let_1", "pub fn main() -> i64 { let p: { v: i64 | v > 0 } = 5; println(p); 0 }", "1 refinements")
    assert check_stdout_contains(gbin, "ref_call_1", "fn take_pos(p: { v: i64 | v > 0 }) -> i64 { 100 / p }\npub fn main() -> i64 { println(take_pos(4)); 0 }", "1 refinements")
    assert check_stdout_contains(gbin, "ref_div0_1", "fn take_pos(p: { v: i64 | v > 0 }) -> i64 { 100 / p }\npub fn main() -> i64 { println(take_pos(4)); 0 }", "1 div0")
}

test "negative: static ensures postcondition checking" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    assert check_must_fail(gbin, "ens_bad_tail", "fn bad(x: i64) -> i64 ensures result > 0 { -5 }", "postcondition_violated")
    assert check_must_fail(gbin, "ens_bad_expr", "fn bad(x: i64) -> i64 ensures result > 0 = -5", "postcondition_violated")
    assert check_must_fail(gbin, "ens_bad_ret", "fn bad(x: i64) -> i64 ensures result > 0 { if x == 0 { return 0 }; 1 }", "postcondition_violated")
    assert check_must_fail(gbin, "ens_bad_if", "fn bad(x: i64) -> i64 ensures result > 0 { if x > 0 { x } else { -1 } }", "postcondition_violated")
    assert check_must_fail(gbin, "ens_bad_match", "enum C { A, B }\nfn bad(c: C) -> i64 ensures result > 0 { match c { C.A => 1, C.B => -1 } }", "postcondition_violated")
    assert check_must_fail(gbin, "ens_bad_bool", "fn bad() -> bool ensures result { false }", "postcondition_violated")
    assert check_must_fail(gbin, "ens_nonbool", "fn bad(x: i64) -> i64 ensures result + 1 { x }", "type_mismatch")
    assert check_must_fail(gbin, "ens_undef", "fn bad(x: i64) -> i64 ensures nope > 0 { x }", "undefined_name")
}
