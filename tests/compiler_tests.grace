// tests/compiler_tests.grace — Self-Hosted Language Semantics, DBM Verification,
// Tail Calls, Niche Enums, Arena Bump, Error Handling, and Negative Safety Checks.

use std.str
use std.fs
use std.sys

const BASE_OFFSET: i64 = 100
static mut g_counter: i64 = 0

struct Point {
    x: i64,
    y: i64,
}

impl Point {
    fn sum(self) -> i64 {
        self.x + self.y
    }
}

enum Tree {
    Leaf,
    Node(Tree, Tree),
}

enum Op {
    Zero,
    Add(i64, i64),
    Neg(i64),
}

fn build_tree(d: i64) -> Tree {
    if d <= 0 { return Tree.Leaf }
    Tree.Node(build_tree(d - 1), build_tree(d - 1))
}

fn count_tree(t: Tree) -> i64 {
    match t {
        .Leaf => 1,
        .Node(l, r) => 1 + count_tree(l) + count_tree(r),
    }
}

fn eval_op(op: Op) -> i64 {
    match op {
        .Zero => 0,
        .Add(a, b) => a + b,
        .Neg(x) => -x,
    }
}

// Guaranteed O(1)-stack tail call via `become` (`musttail call fastcc`)
fn tail_sum(n: i64, acc: i64) -> i64 {
    if n <= 0 { return acc }
    become tail_sum(n - 1, acc + n)
}

fn safe_div(a: i64, b: i64) -> i64 throws i64 {
    if b == 0 { throw 404 }
    a / b
}

fn caller_try(a: i64, b: i64) -> i64 throws i64 {
    let q = safe_div(a, b)?
    q * 2
}

test "const, static mut, structs, impl, short-circuit, interp strings" {
    g_counter = 0
    g_counter += BASE_OFFSET
    assert g_counter == 100

    let p = Point { x: 17, y: 25 }
    assert p.x == 17 && p.y == 25
    assert p.sum() == 42

    // Short-circuit && and || must not evaluate RHS when determined
    let zero: i64 = 0
    assert !(zero != 0 && (10 / zero) == 1)
    assert zero == 0 || (10 / zero) == 1

    let name = "Grace"
    let ver: i64 = 2026
    let msg = "Hello $name ${ver + 1} $$ok"
    assert str.eq(msg, "Hello Grace 2027 $$ok")
}

test "niche-optimized recursive enum with Arena bump + tagged multi-variant enum" {
    with Arena.new() {
        let t = build_tree(10)
        assert count_tree(t) == 2047
    }
    assert eval_op(Op.Zero) == 0
    assert eval_op(Op.Add(19, 23)) == 42
    assert eval_op(Op.Neg(7)) == -7
}

test "guaranteed become tail calls (1,000,000 deep with O(1) stack)" {
    let s = tail_sum(1_000_000, 0)
    assert s == 500000500000
}

test "typed throws, try ?, and catch" {
    let ok_val = caller_try(20, 4) catch _ => -1
    assert ok_val == 10
    let err_val = caller_try(20, 0) catch e => e
    assert err_val == 404
}

test "DBM proved bounds and div0 loops" {
    var v = Vec.with_capacity(64)
    for i in 0..64 { v.push(i * 3) }
    var total: i64 = 0
    for i in 0..v.len() {
        total += v[i]
    }
    assert total == 6048

    var d: i64 = 7
    var q: i64 = 0
    if d != 0 {
        q = 49 / d
    }
    assert q == 7
}

fn check_must_fail(grace_bin: str, tag: str, src: str, expected_code: str) -> bool with fs.Read + fs.Write {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_neg_", str.concat(tag, ".grace")))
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

test "negative compiler safety diagnostics (immutability, move, must, escape, borrow, effects, modules, types, regex, sql, void html)" {
    let gbin = sys.env("GRACE_TEST_BIN")
    if str.len(gbin) == 0 { return }

    assert check_must_fail(gbin, "immut", "fn f() { let x = 1; x = 2 }", "cannot_mutate_immutable")
    assert check_must_fail(gbin, "mut_ref", "fn f() { var x = 1; let &r = x; r = 2 }", "cannot_mutate_ref")
    assert check_must_fail(gbin, "move", "fn eat(take x: i64) -> i64 { x }\nfn f() { let a = 5; let _ = eat(take a); println(a) }", "use_after_move")
    assert check_must_fail(gbin, "must", "must fn token() -> i64 { 1 }\nfn f() { token() }", "unused_must")
    assert check_must_fail(gbin, "escape", "fn bad() -> ref i64 { let x = 1; let &r = x; return r }", "dangling_ref_escape")
    assert check_must_fail(gbin, "borrow", "fn swap(mut a: i64, mut b: i64) {}\nfn f() { var x = 1; swap(mut x, mut x) }", "conflicting_mut_borrow")
    assert check_must_fail(gbin, "effect", "use std.fs\nfn pure_fn() -> str { fs.read_text(\"a\") }", "unhandled_effect")
    assert check_must_fail(gbin, "unimp_fs", "fn f() -> str { fs.read_text(\"a\") }", "undefined_name")
    assert check_must_fail(gbin, "undef_var", "fn f() -> i64 { nope_var + 1 }", "undefined_name")
    assert check_must_fail(gbin, "undef_fn", "fn f() { nope_fn(1) }", "undefined_function")
    assert check_must_fail(gbin, "arity", "fn add(a: i64, b: i64) -> i64 { a + b }\nfn f() { let _ = add(1) }", "arity_mismatch")
    assert check_must_fail(gbin, "type_add", "fn f() { let _ = 1 + \"abc\" }", "type_mismatch")
    assert check_must_fail(gbin, "type_let", "fn f() { let x: i64 = \"hi\" }", "type_mismatch")
    assert check_must_fail(gbin, "bad_item", "use std.math.{does_not_exist}\nfn f() {}", "unknown_module_item")
    assert check_must_fail(gbin, "unimp_cli", "fn f() { let _ = Cli.new(\"a\", \"1\", \"d\") }", "undefined_name")
    assert check_must_fail(gbin, "unimp_map", "fn f() { let _ = HashMap.new() }", "undefined_name")
    assert check_must_fail(gbin, "unimp_re", "fn f() { let _ = Regex.compile(\"a+\") }", "undefined_name")
    assert check_must_fail(gbin, "unimp_http", "fn f() { let _ = HttpServer.new() }", "undefined_name")
    assert check_must_fail(gbin, "unimp_req_ty", "fn f(r: Request) -> Response { r }", "undefined_type")
    assert check_must_fail(gbin, "user_rt", "fn f() -> i64 { __rt.str_len(\"hi\") }", "undefined_name")
    assert check_must_fail(gbin, "regex", "fn f() { let _ = re\"[unclosed\" }", "invalid_regex")
    assert check_must_fail(gbin, "sql", "fn f(u: str) { let _ = sql\"SELECT * FROM t WHERE name='$$u'\" }", "sql_injection")
    assert check_must_fail(gbin, "void", "fn f() -> str { html { br { \"oops\" } } }", "void_html_children")
    // Issue #1 soundness regression diagnostics (active-borrow UAF & struct literal/field typing)
    assert check_must_fail(gbin, "vec_uaf", "fn f() { var v = Vec.new(); v.push(1); let &e = v[0]; v.push(2); println(e) }", "borrow_conflict")
    assert check_must_fail(gbin, "vec_uaf_mut", "fn f() { var v = Vec.new(); v.push(1); var &e = mut v[0]; v.push(2); e = 9 }", "borrow_conflict")
    assert check_must_fail(gbin, "vec_uaf_loop", "fn f() { var v = Vec.new(); v.push(1); let &e = v[0]; for k in 0..10 { println(e); v.push(k) } }", "borrow_conflict")
    assert check_must_fail(gbin, "struct_lit_ty", "struct U { pub name: str, pub n: i64 }\nfn f() { let _ = U { name: 42, n: \"abc\" } }", "type_mismatch")
    assert check_must_fail(gbin, "struct_fld_asgn", "struct U { pub name: str, pub n: i64 }\nfn f() { var u = U { name: \"ok\", n: 1 }; u.name = 42 }", "type_mismatch")
    assert check_must_fail(gbin, "struct_unk_fld", "struct U { pub name: str }\nfn f() { let _ = U { name: \"ok\", extra: 1 } }", "unknown_field")
    assert check_must_fail(gbin, "struct_miss_fld", "struct U { pub name: str, pub n: i64 }\nfn f() { let _ = U { name: \"ok\" } }", "missing_field")
    assert check_must_fail(gbin, "struct_dup_fld", "struct U { pub name: str }\nfn f() { let _ = U { name: \"a\", name: \"b\" } }", "duplicate_field")
}
