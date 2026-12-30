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
fn make_tup(n: i64, s: str) -> (i64, str) of(s) { (n, s) }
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

fn ens_str_len(s: str) -> ref str of(s)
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

fn build_run_must_trap_ts(grace_bin: str, tag: str, src: str, opt: str, expected_trap: str) -> bool with fs.Read + fs.Write {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_ts_run_", str.concat(tag, ".grace")))
    let opath = fs.path_join(sys.temp_dir(), str.concat("grace_ts_run_", tag))
    let _ = fs.write_text(fpath, src)
    var bargs = StrVec.with_capacity(6)
    bargs.push(grace_bin)
    bargs.push("build")
    bargs.push(fpath)
    bargs.push(opt)
    bargs.push("-o")
    bargs.push(opath)
    let brc = sys.exec_capture(bargs)
    let _ = fs.remove(fpath)
    if brc != 0 {
        let _ = fs.remove(opath)
        return false
    }
    var rargs = StrVec.with_capacity(1)
    rargs.push(opath)
    let rrc = sys.exec_capture(rargs)
    let err = sys.last_stderr()
    let _ = fs.remove(opath)
    rrc == 101 && str.contains(err, expected_trap)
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

// ===========================================================================
// Modular Ownership, Provenance (`of(...)`), `take`, `copy struct`, Arena
// Escape, `@derive(Clone)` Deep Clone, and DBM Verifier Soundness (ichor#7)
// ===========================================================================

copy struct CopyPt {
    x: i64,
    y: i64,
}

fn id_copy_pt(p: CopyPt) -> CopyPt { p }

static mut g_owned_drops: i64 = 0

struct OwnedCell {
    tag: i64,
    buf: Bytes,
}

impl OwnedCell {
    fn new(tag: i64, text: str) -> OwnedCell {
        OwnedCell { tag: tag, buf: Bytes.from_str(text) }
    }
    fn me(take self) -> OwnedCell { self }
    fn borrow_me(self) -> ref OwnedCell of(self) { self }
    fn borrow_buf(self) -> ref Bytes of(self) { self.buf }
    fn __drop(mut self) {
        g_owned_drops += 1
        self.buf.clear()
    }
}

fn id_bytes_take(take b: Bytes) -> Bytes { b }
fn id_str_take(take s: str) -> str { s }
fn pick_first_ref(a: ref i64, b: ref i64) -> ref i64 of(a) { a }

@derive(Clone)
struct DeepRecord {
    name: str,
    raw: Bytes,
    nums: Vec[i64],
    tags: StrVec,
}

struct PlainPair {
    a: i64,
    b: i64,
}

fn check_must_pass(grace_bin: str, tag: str, src: str) -> bool with fs.Read + fs.Write {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_ts_pass_", str.concat(tag, ".grace")))
    let _ = fs.write_text(fpath, src)
    var argv = StrVec.with_capacity(3)
    argv.push(grace_bin)
    argv.push("check")
    argv.push(fpath)
    let rc = sys.exec_capture(argv)
    let _ = fs.remove(fpath)
    rc == 0
}

test "positive: copy struct, take move, ref T of(...), deep Clone, stack plain struct, scoped Arena" {
    // 1. copy struct: independent value copies, safe return by value & from Arena
    var p1 = CopyPt { x: 10, y: 20 }
    var p2 = p1
    p2.x = 99
    assert p1.x == 10 && p2.x == 99
    var p3 = id_copy_pt(p1)
    p3.y = 77
    assert p1.y == 20 && p3.y == 77
    let sum_ar = with Arena.new() { let cp = CopyPt { x: 3, y: 4 }; cp.x + cp.y }
    assert sum_ar == 7

    // 2. OwnedCell with __drop: `take self` moves without double-free or UAF
    g_owned_drops = 0
    {
        let c1 = OwnedCell.new(42, "grace")
        let c2 = c1.me()
        assert c2.tag == 42 && str.eq(c2.buf.to_str(), "grace")
        let c3 = take c2
        assert c3.tag == 42 && str.eq(c3.buf.to_str(), "grace")
    }
    assert g_owned_drops == 1

    // 3. `ref T of(self)` borrow handle stays valid inside owner's scope, drops owner once
    g_owned_drops = 0
    {
        let c = OwnedCell.new(7, "borrowed")
        let r = c.borrow_me()
        let rb = c.borrow_buf()
        assert r.tag == 7 && rb.len() == 8 && str.eq(rb.to_str(), "borrowed")
    }
    assert g_owned_drops == 1

    // 4. `take Bytes` and `take str` (both owned computed str and static literal via str_dup)
    let b0 = Bytes.from_str("hello")
    let b1 = id_bytes_take(take b0)
    assert b1.len() == 5 && str.eq(b1.to_str(), "hello")
    let s_lit = id_str_take("literal")
    let s_dyn = id_str_take(str.concat("dy", "namic"))
    assert str.eq(s_lit, "literal") && str.eq(s_dyn, "dynamic")

    // 5. Precise per-param provenance: mutating unreferenced param `b` does NOT conflict with `of(a)`
    var a = 10
    var b = 20
    let &ra = pick_first_ref(a, b)
    b = 99
    assert ra == 10 && b == 99

    // 6. @derive(Clone) deep-clones owned fields (no aliasing or double-free!)
    var orig_nums = Vec[i64].new(); orig_nums.push(1); orig_nums.push(2)
    var orig_tags = StrVec.new(); orig_tags.push("alpha")
    let rec = DeepRecord {
        name: str.concat("rec", "_1"),
        raw: Bytes.from_str("abc"),
        nums: take orig_nums,
        tags: take orig_tags,
    }
    var cloned = rec.clone()
    cloned.raw.push(33)
    cloned.nums.push(3)
    cloned.tags.push("beta")
    assert str.eq(rec.name, "rec_1") && str.eq(cloned.name, "rec_1")
    assert rec.raw.len() == 3 && cloned.raw.len() == 4
    assert rec.nums.len() == 2 && cloned.nums.len() == 3
    assert rec.tags.len() == 1 && cloned.tags.len() == 2

    // 7. Non-escaping plain structs in a loop (stack-allocated, zero leak)
    var sum: i64 = 0
    for i in 0..2000 {
        let pp = PlainPair { a: i, b: i + 1 }
        sum += pp.a + pp.b
    }
    assert sum == 2000 * 2000

    // 8. Scoped `with Arena.new()` returning owned scalar & heap Bytes
    let ar_b = with Arena.new() {
        let pp = PlainPair { a: 5, b: 6 }
        Bytes.from_str(str.from_i64(pp.a + pp.b))
    }
    assert str.eq(ar_b.to_str(), "11")
}

test "negative: ichor#7 ownership escape, indirect smuggling, take/move, and copy struct validation" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    // 1. Verbatim ichor#7 exploit (both plain struct and __drop struct)
    let ichor7_plain = "struct Cell { x: i64 }\nimpl Cell { fn me(self) -> Cell { self } }\n"
    let ichor7_drop = "struct Cell { b: Bytes }\nimpl Cell { fn me(self) -> Cell { self } fn __drop(mut self) { self.b.clear() } }\n"
    assert check_must_fail(gbin, "ichor7_plain", ichor7_plain, "borrowed_value_escape")
    assert check_must_fail(gbin, "ichor7_drop", ichor7_drop, "borrowed_value_escape")

    // 2. Identity return smuggling for Bytes, Vec, str
    assert check_must_fail(gbin, "id_bytes", "fn id(b: Bytes) -> Bytes { b }", "borrowed_value_escape")
    assert check_must_fail(gbin, "id_vec", "fn id(v: Vec[i64]) -> Vec[i64] { v }", "borrowed_value_escape")
    assert check_must_fail(gbin, "id_str", "fn id(s: str) -> str { s }", "borrowed_value_escape")

    // 3. Indirect smuggling: static mut, mut out-param, struct/tuple/enum/array/closure/alias/generic
    let cell_def = "struct Cell { x: i64 }\nstruct Wrap { c: Cell }\nenum Opt { Some(Cell), None }\n"
    assert check_must_fail(gbin, "smug_static", cell_def + "static mut G: Cell = 0\nfn bad(c: Cell) { G = c }", "borrowed_value_escape")
    assert check_must_fail(gbin, "smug_out_fld", cell_def + "fn bad(c: Cell, mut out: Wrap) { out.c = c }", "borrowed_value_escape")
    assert check_must_fail(gbin, "smug_wrap", cell_def + "fn bad(c: Cell) -> Wrap { Wrap { c: c } }", "borrowed_value_escape")
    assert check_must_fail(gbin, "smug_tup", cell_def + "fn bad(c: Cell) -> (Cell, i64) { (c, 1) }", "borrowed_value_escape")
    assert check_must_fail(gbin, "smug_enum", cell_def + "fn bad(c: Cell) -> Opt { Opt.Some(c) }", "borrowed_value_escape")
    assert check_must_fail(gbin, "smug_arr", cell_def + "fn bad(c: Cell) -> [Cell; 1] { [c] }", "borrowed_value_escape")
    assert check_must_fail(gbin, "smug_alias", cell_def + "fn bad(c: Cell) -> Cell { var t = c; t }", "borrowed_value_escape")
    assert check_must_fail(gbin, "smug_closure", cell_def + "fn t() { let _ = |c: Cell| -> Cell { c } }", "borrowed_value_escape")
    assert check_must_fail(gbin, "smug_generic", cell_def + "fn id[T](x: T) -> T { x }\nfn t() { let c = Cell { x: 1 }; let _ = id[Cell](c) }", "borrowed_value_escape")
    assert check_must_pass(gbin, "ok_generic_i64", "fn id[T](x: T) -> T { x }\nfn t() -> i64 { id[i64](5) }")

    // 4. `take` move & use-after-move / cannot-move-borrowed
    assert check_must_fail(gbin, "uam_take_let", "fn t() -> i64 { let a = Bytes.new(); let b = take a; a.len() + b.len() }", "use_after_move")
    assert check_must_fail(gbin, "uam_take_self", "struct C { x: i64 }\nimpl C { fn me(take self) -> C { self } }\nfn t() -> i64 { let c = C { x: 1 }; let d = c.me(); c.x + d.x }", "use_after_move")
    assert check_must_fail(gbin, "mv_borrowed", "fn bad(b: Bytes) -> Bytes { take b }", "cannot_move_borrowed")

    // 5. `copy struct` validation
    assert check_must_fail(gbin, "copy_bytes", "copy struct Bad { b: Bytes }", "invalid_copy_struct")
    assert check_must_fail(gbin, "copy_str", "copy struct Bad { s: str }", "invalid_copy_struct")
    assert check_must_fail(gbin, "copy_drop", "copy struct Bad { x: i64 }\nimpl Bad { fn __drop(mut self) {} }", "invalid_copy_struct")
    assert check_must_fail(gbin, "copy_nested", "struct NC { b: Bytes }\ncopy struct Bad { n: NC }", "invalid_copy_struct")
}

test "negative: explicit ref T of(...) provenance, shadowing, mutability, and arena escape" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    let id_ref = "fn id_ref(x: ref i64) -> ref i64 of(x) { x }\n"
    assert check_must_fail(gbin, "prov_local_ret", id_ref + "fn bad() -> ref i64 { let a = 1; id_ref(a) }", "dangling_ref_escape")
    assert check_must_fail(gbin, "prov_local_let", id_ref + "fn bad() -> ref i64 { let a = 1; let &r = id_ref(a); r }", "dangling_ref_escape")
    assert check_must_fail(gbin, "prov_temp_ret", id_ref + "fn bad() -> ref i64 { id_ref(42) }", "dangling_ref_escape")
    assert check_must_fail(gbin, "prov_shadow", "fn sneaky(x: ref i64) -> ref i64 of(x) { let x = 42; x }", "dangling_ref_escape")
    assert check_must_fail(gbin, "prov_branch", "fn bad(c: bool, p: ref i64) -> ref i64 of(p) { let a = 1; if c { a } else { p } }", "dangling_ref_escape")
    assert check_must_fail(gbin, "prov_match", "enum E { A(i64), B }\nfn bad(e: E, p: ref i64) -> ref i64 of(p) { match e { E.A(v) => v, E.B => p } }", "dangling_ref_escape")
    assert check_must_fail(gbin, "prov_lie", "fn lie(a: ref i64, b: ref i64) -> ref i64 of(a) { b }", "provenance_mismatch")
    assert check_must_fail(gbin, "prov_undef", "fn bad(a: ref i64) -> ref i64 of(nope) { a }", "invalid_provenance")
    assert check_must_fail(gbin, "prov_take", "fn bad(take a: Bytes) -> ref Bytes of(a) { a }", "invalid_provenance")
    assert check_must_fail(gbin, "prov_mut", "fn bad(a: ref i64) -> ref mut i64 of(a) { a }", "cannot_mutate_ref")
    assert check_must_fail(gbin, "prov_cell_esc", "struct Cell { x: i64 }\nimpl Cell { fn me(self) -> ref Cell of(self) { self } }\nfn bad() -> ref Cell { let c = Cell { x: 1 }; c.me() }", "dangling_ref_escape")
    assert check_must_fail(gbin, "prov_vec_conf", id_ref + "fn bad() -> i64 { var v = Vec[i64].new(); v.push(1); let &r = id_ref(v[0]); v.push(2); r }", "borrow_conflict")

    // Arena escape checks
    let node_def = "struct Node { x: i64 }\nfn make_node() -> Node { Node { x: 1 } }\n"
    assert check_must_fail(gbin, "arena_ret_lit", node_def + "fn bad() -> Node { with Arena.new() { Node { x: 1 } } }", "arena_escape")
    assert check_must_fail(gbin, "arena_ret_copy", "copy struct CP { x: i64 }\nfn bad() -> CP { with Arena.new() { CP { x: 1 } } }", "arena_escape")
    assert check_must_fail(gbin, "arena_ret_call", node_def + "fn bad() -> Node { with Arena.new() { make_node() } }", "arena_escape")
    assert check_must_fail(gbin, "arena_early_ret", node_def + "fn bad() -> Node { with Arena.new() { let n = Node { x: 1 }; return n }; Node { x: 0 } }", "arena_escape")
    assert check_must_fail(gbin, "arena_outer_var", node_def + "fn bad() -> i64 { var out = Node { x: 0 }; with Arena.new() { out = Node { x: 9 } }; out.x }", "arena_escape")
    assert check_must_fail(gbin, "arena_static", node_def + "static mut G: Node = 0\nfn bad() { with Arena.new() { G = Node { x: 1 } } }", "arena_escape")
    assert check_must_fail(gbin, "arena_outer_vec", node_def + "fn bad() { var v = Vec[Node].new(); with Arena.new() { v.push(Node { x: 1 }) } }", "arena_escape")
}

test "soundness: DBM verifier invalidation on match, check, Evil.len, short-circuit, arg-order, catch, while-cond" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    // 1. match arm mutating x -> must NOT prove 100 / x safe
    let dbm_match = "enum E { A, B }\nfn f(e: E) -> i64 { var x = 1; let _ = match e { E.A => { x = 0; 1 }, E.B => 2 }; 100 / x }\npub fn main() -> i64 { f(E.B) }\n"
    assert check_stdout_contains(gbin, "dbm_match_mut", dbm_match, "0 div0")

    // 2. non-diverging `check x > 0 else {}` -> must NOT prove 100 / x safe
    let dbm_check = "fn f(x: i64) -> i64 { check x > 0 else {}; 100 / x }\npub fn main() -> i64 { f(1) }\n"
    assert check_stdout_contains(gbin, "dbm_check_nondiv", dbm_check, "0 div0")

    // 3. Evil.len() struct spoofing -> must NOT prove v[i] bounds safe
    let dbm_evil_len = "struct Evil { n: i64 }\nimpl Evil { fn len(self) -> i64 { 100 } }\nfn f(e: Evil, v: Vec[i64]) -> i64 { var i = 0; var s = 0; while i < e.len() { s += v[i]; i += 1 }; s }\npub fn main() -> i64 { 0 }\n"
    assert check_stdout_contains(gbin, "dbm_evil_len", dbm_evil_len, "0 bounds")

    // 4. `&&` RHS mutation invalidating LHS fact -> must NOT prove 100 / x safe
    let dbm_and_mut = "fn f(mut x: i64) -> i64 { if x > 0 && { x = 0; true } { return 100 / x }; 0 }\npub fn main() -> i64 { f(0) }\n"
    assert check_stdout_contains(gbin, "dbm_and_mut", dbm_and_mut, "0 div0")

    // 5. Call argument mutation (`first_pos(x, { x = 5; 0 })`) -> must NOT prove `requires a > 0`
    let dbm_arg_mut = "fn first_pos(a: i64, b: i64) -> i64 requires a > 0 { a + b }\nfn f() -> i64 { var x = 0; first_pos(x, { x = 5; 0 }) }\npub fn main() -> i64 { 0 }\n"
    assert check_stdout_contains(gbin, "dbm_arg_mut", dbm_arg_mut, "0 preconditions")

    // 6. `catch` arm mutating x -> must NOT prove 100 / x safe
    let dbm_catch_mut = "fn might() -> i64 throws str { 1 }\nfn f() -> i64 { var x = 1; let _ = might() catch _e { x = 0; 0 }; 100 / x }\npub fn main() -> i64 { f() }\n"
    assert check_stdout_contains(gbin, "dbm_catch_mut", dbm_catch_mut, "0 div0")

    // 7. `while` condition mutating x -> must NOT prove 100 / x safe
    let dbm_while_cond = "fn f(mut x: i64) -> i64 { if x <= 0 { return 0 }; var k = 0; while ({ x = 0; k < 1 }) { k += 1; return 100 / x }; 0 }\npub fn main() -> i64 { 0 }\n"
    assert check_stdout_contains(gbin, "dbm_while_cond", dbm_while_cond, "0 div0")
}

test "soundness: u64 signedness, cast truncation, refinement/ensures, and private vs pub differential" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    // 1. u64::MAX < 100 must be VIOLATED (never proved via signed -1 < 100), both private and pub
    assert check_must_fail(gbin, "u64_max_lt100_priv",
        "fn f(x: u64) -> u64 requires x < 100 { x }\npub fn main() -> i64 { let _ = f(18446744073709551615); 0 }\n",
        "precondition_violated")
    assert check_must_fail(gbin, "u64_max_lt100_pub",
        "pub fn f(x: u64) -> u64 requires x < 100 { x }\npub fn main() -> i64 { let _ = f(18446744073709551615); 0 }\n",
        "precondition_violated")
    assert check_must_fail(gbin, "u64_max_lt100_local",
        "fn f(x: u64) -> u64 requires x < 100 { x }\npub fn main() -> i64 { let v: u64 = 18446744073709551615; let _ = f(v); 0 }\n",
        "precondition_violated")
    assert check_must_fail(gbin, "u64_max_lt100_cast",
        "fn f(x: u64) -> u64 requires x < 100 { x }\npub fn main() -> i64 { let _ = f(-1 as u64); 0 }\n",
        "precondition_violated")
    assert check_must_fail(gbin, "u64_max_lt100_ref",
        "fn f(x: { v: u64 | v < 100 }) -> u64 { x }\npub fn main() -> i64 { let _ = f(18446744073709551615); 0 }\n",
        "refinement_violated")
    assert check_must_fail(gbin, "u64_max_lt100_ens",
        "fn f() -> u64 ensures result < 100 { 18446744073709551615 }\npub fn main() -> i64 { let _ = f(); 0 }\n",
        "postcondition_violated")

    // 2. 2^63 (9223372036854775808) > 0 on u64 must be PROVED (never rejected as signed i64::MIN <= 0)
    assert check_stdout_contains(gbin, "u64_hi_gt0_req",
        "fn f(x: u64) -> u64 requires x > 0 { x }\npub fn main() -> i64 { let _ = f(9223372036854775808); 0 }\n",
        "1 preconditions")
    assert check_stdout_contains(gbin, "u64_hi_gt0_local",
        "fn f(x: u64) -> u64 requires x > 0 { x }\npub fn main() -> i64 { let v: u64 = 9223372036854775808; let _ = f(v); 0 }\n",
        "1 preconditions")
    assert check_stdout_contains(gbin, "u64_hi_gt0_ref",
        "fn f(x: { v: u64 | v > 0 }) -> u64 { x }\npub fn main() -> i64 { let _ = f(9223372036854775808); 0 }\n",
        "1 refinements")
    assert check_must_pass(gbin, "u64_hi_gt0_ens",
        "fn f() -> u64 ensures result > 0 { 9223372036854775808 }\npub fn main() -> i64 { let _ = f(); 0 }\n")
    assert check_stdout_contains(gbin, "u64_hi_add_gt0",
        "fn f(x: u64) -> u64 requires x > 0 { x }\npub fn main() -> i64 { let _ = f(9223372036854775807u64 + 1u64); 0 }\n",
        "1 preconditions")

    // 3. Explicit cast truncation: (256 as u8) == 0, (128 as i8) == -128
    assert check_must_fail(gbin, "cast_u8_zero_priv",
        "fn div42(d: u8) -> u8 requires d != 0 { 42 / d }\npub fn main() -> i64 { let _ = div42(256 as u8); 0 }\n",
        "precondition_violated")
    assert check_must_fail(gbin, "cast_u8_zero_pub",
        "pub fn div42(d: u8) -> u8 requires d != 0 { 42 / d }\npub fn main() -> i64 { let _ = div42(256 as u8); 0 }\n",
        "precondition_violated")
    assert check_must_fail(gbin, "cast_u8_zero_ref",
        "fn div42(d: { v: u8 | v != 0 }) -> u8 { 42 / d }\npub fn main() -> i64 { let _ = div42(256 as u8); 0 }\n",
        "refinement_violated")
    assert check_must_fail(gbin, "cast_u8_zero_ens",
        "fn f() -> u8 ensures result != 0 { 256 as u8 }\npub fn main() -> i64 { let _ = f(); 0 }\n",
        "postcondition_violated")
    assert check_must_fail(gbin, "cast_i8_neg",
        "fn f(x: i8) -> i8 requires x > 0 { x }\npub fn main() -> i64 { let _ = f(128 as i8); 0 }\n",
        "precondition_violated")
    assert check_must_fail(gbin, "cast_u64_to_i64_neg",
        "fn f(x: i64) -> i64 requires x > 0 { x }\npub fn main() -> i64 { let u: u64 = 9223372036854775808; let _ = f(u as i64); 0 }\n",
        "precondition_violated")
    assert check_stdout_contains(gbin, "cast_u8_eq0_ok",
        "fn f(x: u8) -> u8 requires x == 0 { x }\npub fn main() -> i64 { let _ = f(256 as u8); 0 }\n",
        "1 preconditions")

    // 4. Runtime differential tests: private `fn` vs `pub fn` must trap identically (never SIGFPE!)
    let id_hdr = "@noinline fn id(x: i64) -> i64 { x }\n@noinline fn id_u64(x: u64) -> u64 { x }\n@noinline fn id_b(b: bool) -> bool { b }\n"

    // 4a. Non-constant narrowing cast `x as u8` from `x > 0`
    let cast_priv = id_hdr + "fn div42(d: u8) -> u8 requires d != 0 { 42 / d }\nfn caller(x: i64) -> u8 requires x > 0 { div42(x as u8) }\npub fn main() -> i64 { println(caller(id(256)) as i64); 0 }\n"
    let cast_pub = id_hdr + "pub fn div42(d: u8) -> u8 requires d != 0 { 42 / d }\nfn caller(x: i64) -> u8 requires x > 0 { div42(x as u8) }\npub fn main() -> i64 { println(caller(id(256)) as i64); 0 }\n"
    assert build_run_must_trap_ts(gbin, "diff_cast_priv_o0", cast_priv, "-O0", "precondition_failed")
    assert build_run_must_trap_ts(gbin, "diff_cast_priv_o2", cast_priv, "-O2", "precondition_failed")
    assert build_run_must_trap_ts(gbin, "diff_cast_pub_o2", cast_pub, "-O2", "precondition_failed")

    // 4b. Implicit narrowing `i64 -> u8` on parameter passing from `x > 0`
    let impl_narrow_priv = id_hdr + "fn div42(d: u8) -> u8 requires d != 0 { 42 / d }\nfn caller(x: i64) -> u8 requires x > 0 { div42(x) }\npub fn main() -> i64 { println(caller(id(256)) as i64); 0 }\n"
    let impl_narrow_pub = id_hdr + "pub fn div42(d: u8) -> u8 requires d != 0 { 42 / d }\nfn caller(x: i64) -> u8 requires x > 0 { div42(x) }\npub fn main() -> i64 { println(caller(id(256)) as i64); 0 }\n"
    assert build_run_must_trap_ts(gbin, "diff_narrow_priv_o2", impl_narrow_priv, "-O2", "precondition_failed")
    assert build_run_must_trap_ts(gbin, "diff_narrow_pub_o2", impl_narrow_pub, "-O2", "precondition_failed")

    // 4c. Sign-flipping cast `u64 -> i64` from `y > 0`
    let sign_flip = id_hdr + "fn pos_i64(x: i64) -> i64 requires x > 0 { x }\nfn caller(y: u64) -> i64 requires y > 0 { pos_i64(y as i64) }\npub fn main() -> i64 { println(caller(id_u64(9223372036854775808))); 0 }\n"
    assert build_run_must_trap_ts(gbin, "diff_sign_flip_o2", sign_flip, "-O2", "precondition_failed")

    // 4d. Reflexive `a == b` across mismatched param types (`u8` vs `i64`)
    let refl_mism = id_hdr + "fn bad_eq(a: u8, b: i64) -> i64 requires a == b { a as i64 }\npub fn main() -> i64 { let x = id(256); println(bad_eq(x, x)); 0 }\n"
    assert build_run_must_trap_ts(gbin, "diff_refl_mism_o2", refl_mism, "-O2", "precondition_failed")

    // 4e. Branch join with conflicting `g_loc_const` (`var x = 0; if cond { x = 2 }; div42(x)`)
    let cjoin_if = id_hdr + "fn div42(d: i64) -> i64 requires d != 0 { 42 / d }\npub fn main() -> i64 { var x: i64 = 0; if id_b(false) { x = 2 }; println(div42(x)); 0 }\n"
    let cjoin_ifelse = id_hdr + "fn div42(d: i64) -> i64 requires d != 0 { 42 / d }\npub fn main() -> i64 { var x: i64 = 1; if id_b(true) { x = 0 } else { x = 2 }; println(div42(x)); 0 }\n"
    assert build_run_must_trap_ts(gbin, "cjoin_if_o2", cjoin_if, "-O2", "precondition_failed")
    assert build_run_must_trap_ts(gbin, "cjoin_ifelse_o2", cjoin_ifelse, "-O2", "precondition_failed")

    // 4f. Wrapping narrow arithmetic (`200u8 + 56u8 == 0u8`) passed to `requires d != 0`
    let wrap_u8_add = "fn div42(d: u8) -> u8 requires d != 0 { 42 / d }\npub fn main() -> i64 { println(div42(200u8 + 56u8) as i64); 0 }\n"
    assert build_run_must_trap_ts(gbin, "wrap_u8_add_o2", wrap_u8_add, "-O2", "precondition_failed")

    // 4g. Type-aliased refinement type (compile-time violation & runtime trap, both private and pub)
    assert check_must_fail(gbin, "alias_ref_ct",
        "type Pos = { v: i64 | v > 0 }\nfn f(x: Pos) -> i64 { 42 / x }\npub fn main() -> i64 { let _ = f(0); 0 }\n",
        "refinement_violated")
    let alias_ref_rt = id_hdr + "type Pos = { v: i64 | v > 0 }\nfn f(x: Pos) -> i64 { 42 / x }\npub fn main() -> i64 { println(f(id(0))); 0 }\n"
    assert build_run_must_trap_ts(gbin, "alias_ref_rt_o2", alias_ref_rt, "-O2", "refinement_failed")

    // 4h. Closure parameter refinement must not be elided
    let clos_ref_rt = id_hdr + "pub fn main() -> i64 { let cl = |d: { v: u8 | v != 0 }| -> u8 { 42 / d }; println(cl(id(256) as u8) as i64); 0 }\n"
    assert build_run_must_trap_ts(gbin, "clos_ref_rt_o2", clos_ref_rt, "-O2", "refinement_failed")
}

test "soundness: DBM u64 index OOB, span addition overflow, compound-add wrap, and preserved hot-loop proofs" {
    let gbin = resolve_test_bin()
    assert str.len(gbin) > 0

    // 1. u64 index `i >= 0 && i < v.len()` must NOT elide bounds check (traps index_oob)
    let oob_u64 = "pub fn oob(v: Vec[i64], i: u64) -> i64 { if i >= 0 && i < v.len() { return v[i] }; -999 }\npub fn main() -> i64 { var v = Vec[i64].new(); v.push(111); v.push(222); println(oob(v, 18446744073709551615)); 0 }\n"
    assert check_stdout_contains(gbin, "oob_u64_chk", oob_u64, "0 bounds")
    assert build_run_must_trap_ts(gbin, "oob_u64_run_o2", oob_u64, "-O2", "index_oob")

    // 2. Unbounded param `i >= 0 && i + 4 <= v.len()` wraps at i64::MAX - 1 -> must NOT elide bounds check
    let oob_span = "pub fn oob(v: Vec[i64], i: i64) -> i64 { if i >= 0 && i + 4 <= v.len() { return v[i] }; -999 }\npub fn main() -> i64 { var v = Vec[i64].new(); v.push(1); v.push(2); v.push(3); v.push(4); println(oob(v, 0x7FFFFFFFFFFFFFFE)); 0 }\n"
    assert check_stdout_contains(gbin, "oob_span_chk", oob_span, "0 bounds")
    assert build_run_must_trap_ts(gbin, "oob_span_run_o2", oob_span, "-O2", "index_oob")

    // 3. Compound addition wrap `i = 0x7FFFFFFFFFFFFFF0; i += 32` -> must NOT keep LF_NONNEG
    let oob_add = "pub fn main() -> i64 { var v = Vec[i64].new(); v.push(1); v.push(2); var i: i64 = 0x7FFFFFFFFFFFFFF0; i += 32; if i < v.len() { println(v[i]) }; 0 }\n"
    assert check_stdout_contains(gbin, "oob_add_chk", oob_add, "0 bounds")
    assert build_run_must_trap_ts(gbin, "oob_add_run_o2", oob_add, "-O2", "index_oob")

    // 4. Positive: legitimate hot loops STILL prove bounds & u64 div0 (no optimization regression)
    let hot_span = "pub fn sum8(v: Vec[i64]) -> i64 { var i: i64 = 0; var acc: i64 = 0; while i + 8 <= v.len() { acc += v[i]; i += 8 }; acc }\npub fn main() -> i64 { 0 }\n"
    assert check_stdout_contains(gbin, "hot_span_ok", hot_span, "1 bounds")
    let hot_for = "pub fn sum_for(v: Vec[i64]) -> i64 { var acc: i64 = 0; for i in 0..v.len() { acc += v[i] }; acc }\npub fn main() -> i64 { 0 }\n"
    assert check_stdout_contains(gbin, "hot_for_ok", hot_for, "1 bounds")
    let hot_u64_div = "fn div_u64(d: u64) -> u64 requires d > 0 { 42u64 / d }\npub fn main() -> i64 { let x: u64 = 7; if x > 0 { let _ = div_u64(x) }; 0 }\n"
    assert check_stdout_contains(gbin, "hot_u64_div_ok", hot_u64_div, "1 div0, 1 preconditions")
}
