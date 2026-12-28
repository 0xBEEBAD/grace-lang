//! Exhaustive Grace Compiler, Verifier, VM, LLVM Native, Wasm32 & Tooling Test Suite.

use grace::check_source;
use grace::diag::DiagBag;
use grace::fmt::format_source;
use grace::hash::IncrementalCache;
use grace::lint::lint_file;
use grace::llvm_codegen::{LlvmBuildOptions, LlvmCodegen};
use grace::manifest::PackageManifest;
use grace::parser::Parser;
use grace::span::SourceMap;
use grace::vm::{TapeState, Vm};
use grace::wasm_codegen::WasmEmitter;
use std::io::Write;
use std::process::{Command, Stdio};

fn assert_clean(src: &str) {
    let u = check_source("test.grace", src, None);
    assert!(
        !u.diags.has_errors(),
        "expected zero errors, got:\n{}",
        u.diags.render_all(&u.sources, false)
    );
}

fn assert_has_error(src: &str, expected_code: &str) {
    let u = check_source("test.grace", src, None);
    let cs: Vec<&str> = u.diags.diags.iter().map(|d| d.code.as_str()).collect();
    assert!(
        cs.contains(&expected_code),
        "expected error `{expected_code}`, got {cs:?}\n{}",
        u.diags.render_all(&u.sources, false)
    );
}

// =========================================================================
// 1. Lexer & Parser Coverage
// =========================================================================

#[test]
fn lex_nestable_comments_raw_and_block_strings() {
    assert_clean(
        r##"
/* outer /* nested comment */ still outer */
pub fn demo() -> str {
    let raw = r#"hello "world" $not_interp"#
    let block = """
        line one
        line two
        """
    let bytes = b"ABC\x00"
    let cstr = c"hello"
    let ch = 'λ'
    let bch = b'Z'
    let _ = (raw, block, bytes, cstr, ch, bch)
    "ok $$100"
}
"##,
    );
}

// =========================================================================
// 2. Ownership, Immutability, Provenance & Split Borrows
// =========================================================================

#[test]
fn rejects_mutating_let_binding() {
    assert_has_error(
        r#"
fn bad() {
    let x: i64 = 1
    x = 2
}
"#,
        "cannot_mutate_immutable",
    );
}

#[test]
fn rejects_mutating_immutable_ref_fixing_blood_rule6() {
    assert_has_error(
        r#"
struct Row { pub n: i64 }
fn bad(rows: Vec[Row]) {
    let r = rows[0]
    r.n = 5
}
"#,
        "cannot_mutate_ref",
    );
}

#[test]
fn rejects_local_provenance_escape() {
    assert_has_error(
        r#"
fn bad() -> ref str of(static) {
    let local = "temp".to_owned()
    let view: ref str = local[..2]
    view
}
"#,
        "provenance_escape",
    );
}

#[test]
fn rejects_local_arena_escape_but_accepts_caller_arena() {
    assert_has_error(
        r#"
fn bad(src: str) -> [ref str of(src)] of(src) {
    var local_arena = Arena.new()
    src.split(",").collect_in(mut local_arena)
}
"#,
        "arena_escape",
    );

    assert_clean(
        r#"
pub fn good(mut arena: Arena, src: str) -> [ref str of(src)] of(arena) {
    src.split(",").collect_in(mut arena)
}
"#,
    );
}

#[test]
fn enforces_modular_return_provenance_contract() {
    // Missing `of(...)` with 2 borrowing params
    assert_has_error(
        r#"
pub fn pick(a: str, b: str, first: bool) -> ref str {
    if first { a } else { b }
}
"#,
        "ambiguous_return_provenance",
    );

    // Body returns borrow from `b`, but signature only promised `of(a)`!
    assert_has_error(
        r#"
pub fn liar(a: str, b: str) -> ref str of(a) {
    let _ = a
    b[..1]
}
"#,
        "provenance_mismatch",
    );

    // Explicit `of(a, b)` passes cleanly
    assert_clean(
        r#"
pub fn pick(a: str, b: str, first: bool) -> ref str of(a, b) {
    if first { a[..1] } else { b[..1] }
}
"#,
    );
}

#[test]
fn modular_split_borrow_allows_disjoint_and_rejects_overlap_with_polonius_release() {
    // Disjoint split borrow passes!
    assert_clean(
        r#"
struct Player { pub name: str, pub score: u64 }
impl Player {
    pub fn award(self.{mut score}, pts: u64) { self.score += pts }
    pub fn rename(self.{mut name}, n: str) { self.name = n }
}
fn ok(mut p: Player) -> u64 {
    let nm: ref str = p.name
    p.award(10)
    assert nm == p.name
    p.score
}
"#,
    );

    // Overlapping borrow while `nm` is STILL used afterward -> rejected!
    assert_has_error(
        r#"
struct Player { pub name: str, pub score: u64 }
impl Player {
    pub fn rename(self.{mut name}, n: str) { self.name = n }
}
fn conflict(mut p: Player) {
    let nm: ref str = p.name
    p.rename("Bob")
    assert nm == "Ada"
}
"#,
        "live_borrow_conflict",
    );

    // Polonius last-use release: `nm` NOT used after `p.rename` -> accepted!
    assert_clean(
        r#"
struct Player { pub name: str, pub score: u64 }
impl Player {
    pub fn rename(self.{mut name}, n: str) { self.name = n }
}
fn polonius_ok(mut p: Player) {
    let nm: ref str = p.name
    assert nm == "Ada"
    p.rename("Bob")
}
"#,
    );

    // Accessing unprojected field inside split-borrow method -> rejected!
    assert_has_error(
        r#"
struct Player { pub name: str, pub score: u64 }
impl Player {
    pub fn sneak(self.{mut score}) {
        let _ = self.name
    }
}
"#,
        "unprojected_field_access",
    );
}

// =========================================================================
// 3. `must` Linearity, Conditional-Drop Containers, Copy & Defer Safety
// =========================================================================

#[test]
fn must_obligations_and_conditional_drop_vec() {
    // Dropping a `must` File without closing -> rejected!
    assert_has_error(
        r#"
must struct Handle { fd: i64 }
fn leak() {
    let h = Handle { fd: 3 }
}
"#,
        "must_not_consumed",
    );

    // Conditional linearity: `Vec[Handle]` automatically becomes `must` -> dropping leaks!
    assert_has_error(
        r#"
must struct Handle { fd: i64 }
fn leak_vec() {
    var hs: Vec[Handle] = []
    hs.push(Handle { fd: 3 })
}
"#,
        "must_not_consumed",
    );

    // Consuming `Vec[Handle]` via `for take h in hs` discharges obligation cleanly!
    assert_clean(
        r#"
must struct Handle { fd: i64 }
impl Handle {
    pub fn close(take self) { let Handle { fd: _ } = self }
}
fn clean_vec() {
    var hs: Vec[Handle] = []
    hs.push(Handle { fd: 3 })
    for take h in hs {
        h.close()
    }
}
"#,
    );

    // `use mut` automatically discharges `must` resource!
    assert_clean(
        r#"
must struct Handle { fd: i64 }
impl Handle {
    pub fn close(take self) { let Handle { fd: _ } = self }
}
fn clean_use() {
    use mut h = Handle { fd: 3 }
    let _ = h.fd
}
"#,
    );

    // `use_after_move` after `take`
    assert_has_error(
        r#"
struct Boxed { name: str }
fn consume(take b: Boxed) { let _ = b }
fn bad() {
    let b = Boxed { name: "x" }
    consume(take b)
    let _ = b.name
}
"#,
        "use_after_move",
    );

    // `copy enum` with non-Copy `str` payload -> rejected!
    assert_has_error(
        r#"
copy enum BadCopy { Name(str) }
"#,
        "invalid_copy_type",
    );

    // `return` inside `defer` -> rejected!
    assert_has_error(
        r#"
fn bad() -> i64 {
    defer { return 1 }
    0
}
"#,
        "jump_out_of_defer",
    );

    // Non-tail `become` -> rejected!
    assert_has_error(
        r#"
fn f(n: i64) -> i64 {
    if n <= 0 { return 0 }
    1 + become f(n - 1)
}
"#,
        "non_tail_become",
    );
}

// =========================================================================
// 4. Algebraic Effects, One-Shot `resume`, Capabilities & Manifest Audit
// =========================================================================

#[test]
fn algebraic_effects_one_shot_and_capabilities() {
    // Calling effect op in pure fn -> rejected!
    assert_has_error(
        r#"
effect Log { sync fn info(m: str) }
fn pure_fn() {
    Log.info("nope")
}
"#,
        "unhandled_effect",
    );

    // Calling `resume` twice in one `ctl` arm -> rejected (one-shot linearity)!
    assert_has_error(
        r#"
effect Flip { ctl fn flip() -> bool }
fn bad(f: fn() -> () with Flip) {
    handle f() with Flip {
        ctl flip() => {
            resume(true)
            resume(false)
        }
    }
}
"#,
        "resume_used_twice",
    );

    // Least-privilege package manifest denies `.FsRead` when `caps: []`!
    let mut sm = SourceMap::new();
    let m_src = r#"Package { name: "sandboxed", caps: [] }"#;
    let fid = sm.add_file("package.grace", m_src);
    let mut md = DiagBag::new();
    let manifest = PackageManifest::parse(fid, m_src, &mut md);
    assert!(!md.has_errors());

    let res = check_source(
        "main.grace",
        "pub fn main() with fs.Read { let _ = fs.read_text(\"secret\") }",
        Some(&manifest),
    );
    assert!(
        res.diags.diags.iter().any(|d| d.code == "capability_denied"),
        "expected capability_denied, got {:?}",
        res.diags.diags
    );

    // Granting `.FsRead` in `package.grace` allows it!
    let m2_src = r#"Package { name: "allowed", caps: [.FsRead] }"#;
    let fid2 = sm.add_file("package.grace", m2_src);
    let manifest2 = PackageManifest::parse(fid2, m2_src, &mut md);
    let res2 = check_source(
        "main.grace",
        "pub fn main() with fs.Read { let _ = fs.read_text(\"ok\") }",
        Some(&manifest2),
    );
    assert!(!res2.diags.has_errors(), "{:?}", res2.diags.diags);
}

// =========================================================================
// 5. Octagon / DBM Static Relational Verifier
// =========================================================================

#[test]
fn dbm_proves_and_rejects_preconditions_bounds_and_refinements() {
    // Unproved precondition: `buf.len() >= 12`, calling `read_u32(buf, 10)` needs `10 + 4 = 14 <= 12` -> FALSE!
    assert_has_error(
        r#"
pub fn read_u32(buf: [u8], at: usize) -> u32
    requires at + 4 <= buf.len()
{
    u32.from_be_bytes(buf[at..at + 4])
}
pub fn bad(buf: [u8]) -> u32 throws u8 {
    check buf.len() >= 12 else throw 1
    read_u32(buf, 10)
}
"#,
        "unproved_precondition",
    );

    // Valid relational proof: `buf.len() >= 12`, `read_u32(buf, 8)` -> `8 + 4 <= 12 <= buf.len()` PROVED!
    let u = check_source(
        "ok_dbm.grace",
        r#"
pub fn read_u32(buf: [u8], at: usize) -> u32
    requires at + 4 <= buf.len()
{
    u32.from_be_bytes(buf[at..at + 4])
}
pub fn good(buf: [u8]) -> u32 throws u8 {
    check buf.len() >= 12 else throw 1
    read_u32(buf, 8)
}
"#,
        None,
    );
    assert!(!u.diags.has_errors());
    assert_eq!(u.proofs.discharged_preconditions, 1);
    assert!(u.proofs.discharged_bounds.len() >= 1);

    // Refined `where` type static verification!
    assert_has_error(
        r#"
type Percent = u8 where self <= 100
fn bad() { let _ = Percent(150) }
"#,
        "unproved_refinement",
    );

    let r_ok = check_source(
        "refined.grace",
        r#"
type Percent = u8 where self <= 100
fn good(n: u8) {
    let _ = Percent(75)
    if n <= 100 {
        let _ = Percent(n)
    }
}
"#,
        None,
    );
    assert!(!r_ok.diags.has_errors());
    assert_eq!(r_ok.proofs.discharged_refinements, 2);

    // Postcondition `ensures` rejected when broken!
    assert_has_error(
        r#"
fn always_pos() -> i64
    ensures { r => r > 0 }
{
    0
}
"#,
        "unproved_postcondition",
    );
}

// =========================================================================
// 6. Compile-Time Tagged Literals (`re"..."`, `sql"..."`)
// =========================================================================

#[test]
fn comptime_rejects_malformed_regex_and_sql() {
    assert_has_error(r#"const BAD = re"[z-a""#, "invalid_regex_literal");
    assert_has_error(r#"const BAD = re"*oops""#, "invalid_regex_literal");
    assert_has_error(r#"fn q() { let _ = sql"SELEKT * FROM t" }"#, "invalid_sql_literal");
    assert_has_error(r#"fn q() { let _ = sql"SELECT * FROM t WHERE a = 'unclosed" }"#, "invalid_sql_literal");
}

// =========================================================================
// 7. Incremental Cache & Modular Signature Firewall
// =========================================================================

#[test]
fn incremental_cache_firewall_skips_callers_on_body_edit_and_skips_unrelated_tests() {
    let v1 = r#"
pub fn helper(x: i64) -> i64 { x + 1 }
pub fn caller(y: i64) -> i64 { helper(y) * 2 }
pub fn unrelated(z: i64) -> i64 { z * 3 }
test "uses caller" { assert caller(2) == 6 }
test "uses unrelated" { assert unrelated(2) == 6 }
"#;
    // Edit ONLY the body of `helper` (signature identical!)
    let v2 = r#"
pub fn helper(x: i64) -> i64 { x + 10 }
pub fn caller(y: i64) -> i64 { helper(y) * 2 }
pub fn unrelated(z: i64) -> i64 { z * 3 }
test "uses caller" { assert caller(2) == 24 }
test "uses unrelated" { assert unrelated(2) == 6 }
"#;

    let mut sm = SourceMap::new();
    let mut d = DiagBag::new();
    let f1 = sm.add_file("v1.grace", v1);
    let ast1 = Parser::parse_str(f1, v1, &mut d);
    let fp1 = IncrementalCache::fingerprint_file(&ast1);

    let mut cache = IncrementalCache::open(None);
    for (name, fp) in &fp1 {
        cache.record_check(name, fp.body_hash, true, String::new());
        if name.starts_with("test::") {
            cache.record_test(name, fp.body_hash, true, String::new());
        }
    }
    cache.commit(fp1);

    let f2 = sm.add_file("v2.grace", v2);
    let ast2 = Parser::parse_str(f2, v2, &mut d);
    let fp2 = IncrementalCache::fingerprint_file(&ast2);
    let plan = cache.plan_incremental(&fp2);

    // Modular signature firewall: `caller` is NOT re-typechecked because `helper`'s signature didn't change!
    assert!(plan.body_only_changed.contains(&"helper".to_string()));
    assert!(!plan.defs_to_recheck.contains("caller"));
    assert!(!plan.defs_to_recheck.contains("unrelated"));
    // Reaching tests: `uses caller` runs (reaches `helper`), `uses unrelated` is SKIPPED!
    assert!(plan.tests_to_run.contains("test::uses caller"));
    assert!(plan.tests_skipped.contains("test::uses unrelated"));
}

// =========================================================================
// 8. Property Testing Automatic Shrinking & `gt1_` Replay Token
// =========================================================================

#[test]
fn property_test_shrinks_pagination_bug_to_minimal_counterexample_and_replays() {
    let src = r#"
fn page_count(rows: u64) -> u64 { rows / 25 }

test "all rows fit on pages" (seed: u64, mut t: Tape) {
    let rows = t.pick(1000)
    assert page_count(rows) * 25 >= rows
}
"#;
    let u = check_source("prop.grace", src, None);
    assert!(!u.diags.has_errors());
    let mut vm = Vm::new(&u.ast);
    let results = vm.run_all_tests(None);
    assert_eq!(results.len(), 1);
    assert!(!results[0].passed);
    let tok = results[0].replay_token.as_ref().expect("expected replay token");
    // Shrinking reduces any failing row count (e.g. 535) all the way down to minimal counterexample `1`!
    let draws = TapeState::decode_token(tok).unwrap();
    assert_eq!(draws, vec![1], "expected shrunk minimal input [1], got {draws:?}");

    // Replaying the token reproduces the exact failure deterministically!
    let test_decl = match &u.ast.items[1].kind {
        grace::ast::ItemKind::Test(t) => t,
        _ => unreachable!(),
    };
    let replayed = vm.run_single_test(test_decl, Some(tok));
    assert!(!replayed.passed);
}

// =========================================================================
// 9. Native LLVM 23 Backend: DBM Check Elision, `musttail` TCO & Native Deterministic Race!
// =========================================================================

#[test]
fn llvm_backend_elides_proved_bounds_and_div0_checks_in_ir() {
    let src = r#"
pub fn safe_get_and_div(v: [i64], i: usize, d: i64) -> i64
    requires i < v.len() && d >= 1
{
    let x = v[i]
    x / d
}
"#;
    let u = check_source("elide.grace", src, None);
    assert!(!u.diags.has_errors());
    let mut cg = LlvmCodegen::new(&u.proofs);
    let ir = cg.emit_module(&u.ast);
    assert_eq!(cg.elided_bounds_checks, 1, "expected 1 DBM-elided bounds check\n{ir}");
    assert_eq!(cg.elided_div0_checks, 1, "expected 1 DBM-elided div0 check\n{ir}");
    assert!(ir.contains("[PROVED BY DBM] bounds check elided"));
    assert!(ir.contains("getelementptr inbounds i64"));
    assert!(!ir.contains("call i64 @grace_vec_get_checked"));
    assert!(ir.contains("[PROVED BY DBM] div-by-zero check elided"));
}

#[test]
fn llvm_backend_executes_5m_musttail_calls_and_native_deterministic_race() {
    // 1. 5,000,000 `become` tail calls in native x86_64 ELF binary
    let tco_src = std::fs::read_to_string("examples/tailcall_vm.grace").unwrap();
    let u1 = check_source("tailcall_vm.grace", &tco_src, None);
    assert!(!u1.diags.has_errors());
    let bin1 = std::env::temp_dir().join("grace_test_tco_bin");
    let mut cg1 = LlvmCodegen::new(&u1.proofs);
    let ir1 = cg1
        .compile_to_binary(&u1.ast, &bin1, &LlvmBuildOptions::default())
        .unwrap();
    assert!(ir1.contains("musttail call fastcc"));
    let out1 = Command::new(&bin1).output().unwrap();
    let _ = std::fs::remove_file(&bin1);
    assert!(out1.status.success());
    assert_eq!(String::from_utf8_lossy(&out1.stdout).trim(), "12500002500000");

    // 2. Native compiled deterministic virtual-time `task.race`!
    let sim_src = std::fs::read_to_string("examples/deterministic_sim.grace").unwrap();
    let u2 = check_source("deterministic_sim.grace", &sim_src, None);
    assert!(!u2.diags.has_errors());
    let bin2 = std::env::temp_dir().join("grace_test_sim_bin");
    let mut cg2 = LlvmCodegen::new(&u2.proofs);
    let _ = cg2
        .compile_to_binary(&u2.ast, &bin2, &LlvmBuildOptions::default())
        .unwrap();
    let out2 = Command::new(&bin2).output().unwrap();
    let _ = std::fs::remove_file(&bin2);
    assert!(out2.status.success());
    let lines: Vec<&str> = std::str::from_utf8(&out2.stdout).unwrap().lines().collect();
    assert_eq!(lines, vec!["2", "10000000"]);
}

// =========================================================================
// 10. Direct WebAssembly (`--target wasm32`) Verified in Node.js!
// =========================================================================

#[test]
fn wasm32_direct_emitter_produces_compact_executable_module() {
    let src = std::fs::read_to_string("examples/wasm_math.grace").unwrap();
    let u = check_source("wasm_math.grace", &src, None);
    assert!(!u.diags.has_errors());
    let mut emitter = WasmEmitter::new();
    let wasm = emitter.emit(&u.ast).unwrap();
    assert!(wasm.len() < 512, "expected compact wasm module, got {} bytes", wasm.len());

    let wasm_path = std::env::temp_dir().join("grace_suite_test.wasm");
    std::fs::write(&wasm_path, &wasm).unwrap();
    let out = Command::new("node")
        .arg("-e")
        .arg(format!(
            "const fs=require('fs');const m=new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync('{}'))).exports;console.log(m.fib(20n).toString(), m.gcd(1071n, 462n).toString(), m.factorial(12n).toString());",
            wasm_path.display()
        ))
        .output()
        .unwrap();
    let _ = std::fs::remove_file(&wasm_path);
    assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
    assert_eq!(
        String::from_utf8_lossy(&out.stdout).trim(),
        "6765 21 479001600"
    );
}

// =========================================================================
// 11. Formatter, Linter & Live JSON-RPC LSP Server
// =========================================================================

#[test]
fn formatter_and_linter_work_cleanly() {
    let src = r#"
pub fn BadName() {
    var unused_mut = 10
    let s = "hi".to_owned().clone()
    let _ = try { 1 } catch { _ => () }
    let _ = (unused_mut, s)
}
"#;
    let mut sm = SourceMap::new();
    let fid = sm.add_file("lint.grace", src);
    let mut d = DiagBag::new();
    let ast = Parser::parse_str(fid, src, &mut d);
    assert!(!d.has_errors());

    lint_file(&ast, &mut d);
    let warn_codes: Vec<&str> = d.diags.iter().map(|x| x.code.as_str()).collect();
    assert!(warn_codes.contains(&"naming_fn_case"));
    assert!(warn_codes.contains(&"unnecessary_var"));
    assert!(warn_codes.contains(&"redundant_clone"));
    assert!(warn_codes.contains(&"silent_catch"));

    // Formatter produces valid re-parseable Grace code
    let formatted = format_source(&ast);
    let mut d2 = DiagBag::new();
    let fid2 = sm.add_file("fmt.grace", &formatted);
    let _ = Parser::parse_str(fid2, &formatted, &mut d2);
    assert!(!d2.has_errors(), "formatted code failed to re-parse:\n{formatted}");
}

#[test]
fn lsp_stdio_serves_initialize_and_live_diagnostics() {
    let bin = env!("CARGO_BIN_EXE_grace");
    let mut child = Command::new(bin)
        .arg("lsp")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();

    let mut stdin = child.stdin.take().unwrap();
    let send = |w: &mut std::process::ChildStdin, msg: &str| {
        write!(w, "Content-Length: {}\r\n\r\n{}", msg.len(), msg).unwrap();
        w.flush().unwrap();
    };

    send(
        &mut stdin,
        r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
    );
    send(
        &mut stdin,
        r#"{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///demo.grace","text":"fn bad() { let x = 1\n x = 2 }"}}}"#,
    );
    send(
        &mut stdin,
        r#"{"jsonrpc":"2.0","id":2,"method":"shutdown","params":null}"#,
    );
    send(&mut stdin, r#"{"jsonrpc":"2.0","method":"exit","params":null}"#);
    drop(stdin);

    let out = child.wait_with_output().unwrap();
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert!(stdout.contains("grace-lsp"));
    assert!(stdout.contains("publishDiagnostics"));
    assert!(stdout.contains("cannot_mutate_immutable"));
}

// =========================================================================
// 12. Native LLVM Structs & `impl` Split-Borrow Methods End-to-End
// =========================================================================

#[test]
fn llvm_backend_compiles_structs_and_impl_split_borrow_methods() {
    let src = r#"
pub struct Counter {
    pub value: i64
    pub step: i64
}

impl Counter {
    pub fn bump(self.{mut value, step}, times: i64) -> i64 {
        var i: i64 = 0
        while i < times {
            self.value += self.step
            i += 1
        }
        self.value
    }
}

pub fn main() -> i64 {
    var c = Counter { value: 10, step: 5 }
    let after = c.bump(4)
    assert after == 30
    assert c.value == 30
    println(c.value)
    0
}
"#;
    let u = check_source("struct_methods.grace", src, None);
    assert!(!u.diags.has_errors(), "{}", u.diags.render_all(&u.sources, false));
    let bin = std::env::temp_dir().join("grace_test_struct_methods");
    let mut cg = LlvmCodegen::new(&u.proofs);
    cg.compile_to_binary(&u.ast, &bin, &LlvmBuildOptions::default())
        .unwrap();
    let out = Command::new(&bin).output().unwrap();
    let _ = std::fs::remove_file(&bin);
    assert!(out.status.success());
    assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), "30");
}

// =========================================================================
// 13. Cross-Module `pub(read)` Field Visibility Enforcement
// =========================================================================

#[test]
fn cross_module_pub_read_allows_read_and_forbids_external_write() {
    let mod_a = r#"
pub struct Account {
    pub(read) balance: i64
}
impl Account {
    pub fn deposit(mut self, amount: i64) {
        self.balance += amount
    }
}
"#;
    let mod_b = r#"
fn sneak(mut a: Account) -> i64 {
    let cur = a.balance
    a.balance = 999999
    cur
}
"#;
    let mut sm = SourceMap::new();
    let fa = sm.add_file("account.grace", mod_a);
    let fb = sm.add_file("caller.grace", mod_b);
    let mut d = DiagBag::new();
    let asta = Parser::parse_str(fa, mod_a, &mut d);
    let astb = Parser::parse_str(fb, mod_b, &mut d);
    assert!(!d.has_errors());

    let _ = grace::checker::Checker::new(&mut d).check_modules(&[
        ("account".to_string(), &asta),
        ("caller".to_string(), &astb),
    ]);
    assert!(
        d.diags.iter().any(|x| x.code == "readonly_field_write"),
        "expected readonly_field_write across modules, got {:?}",
        d.diags
    );
}

// =========================================================================
// 14. All 9 Showcase Examples Check & Pass Every Test
// =========================================================================

#[test]
fn all_repository_examples_check_and_pass() {
    let examples = [
        "examples/tour.grace",
        "examples/concurrency_and_ui.grace",
        "examples/frame_parser.grace",
        "examples/effects_and_generators.grace",
        "examples/deterministic_sim.grace",
        "examples/linear_resources.grace",
        "examples/comptime_sql_regex.grace",
        "examples/tailcall_vm.grace",
        "examples/wasm_math.grace",
    ];
    for path in examples {
        let src = std::fs::read_to_string(path).unwrap();
        let u = check_source(path, &src, None);
        assert!(
            !u.diags.has_errors(),
            "{path} had static errors:\n{}",
            u.diags.render_all(&u.sources, false)
        );
        let mut vm = Vm::new(&u.ast);
        let results = vm.run_all_tests(None);
        assert!(!results.is_empty(), "{path} had no tests");
        for r in results {
            assert!(r.passed, "{path} :: test `{}` failed: {:?}", r.name, r.message);
        }
    }
}

// =========================================================================
// 15. End-to-End CLI Project Workflow (`new -> check -> test -> run -> audit`)
// =========================================================================

#[test]
fn cli_full_project_lifecycle() {
    let bin = env!("CARGO_BIN_EXE_grace");
    let proj = std::env::temp_dir().join(format!("grace_cli_e2e_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&proj);

    // 1. `grace new`
    let s1 = Command::new(bin).args(["new", proj.to_str().unwrap()]).output().unwrap();
    assert!(s1.status.success(), "{}", String::from_utf8_lossy(&s1.stderr));

    // 2. `grace check` (auto-discovers src/main.grace + package.grace)
    let s2 = Command::new(bin).arg("check").current_dir(&proj).output().unwrap();
    assert!(s2.status.success(), "{}", String::from_utf8_lossy(&s2.stderr));

    // 3. `grace check --json`
    let s2j = Command::new(bin).args(["check", "--json"]).current_dir(&proj).output().unwrap();
    assert!(s2j.status.success());
    assert!(String::from_utf8_lossy(&s2j.stdout).contains("\"ok\":true"));

    // 4. `grace test`
    let s3 = Command::new(bin).arg("test").current_dir(&proj).output().unwrap();
    assert!(s3.status.success(), "{}", String::from_utf8_lossy(&s3.stderr));
    assert!(String::from_utf8_lossy(&s3.stdout).contains("1 passed, 0 failed"));

    // 5. `grace run`
    let s4 = Command::new(bin).arg("run").current_dir(&proj).output().unwrap();
    assert!(s4.status.success());
    assert!(String::from_utf8_lossy(&s4.stdout).contains("Hello, Grace!"));

    // 6. `grace audit`
    let s5 = Command::new(bin).arg("audit").current_dir(&proj).output().unwrap();
    assert!(s5.status.success());
    assert!(String::from_utf8_lossy(&s5.stdout).contains("NONE (strictly pure)"));

    let _ = std::fs::remove_dir_all(&proj);
}
