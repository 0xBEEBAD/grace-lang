// tests/effects_handlers_tests.grace — Exhaustive Tests for User-Defined Algebraic
// Effects, Inline & Named Handlers, Stateful/Capturing Handlers, Nested Overrides,
// Middleware Forwarding, Scoped `abort` Unwinding with `defer`, Thread Isolation,
// and Blood-Style `MemFs` Service Substitution.

use std.str
use std.fs
use std.sys
use std.thread
use std.memfs.{MemFs}

// ---------------------------------------------------------------------------
// User-Defined Effects & Named Handlers
// ---------------------------------------------------------------------------

effect Ask {
    fn ask() -> i64
}

struct Pair {
    a: i64,
    b: str,
}

effect RichOps {
    fn add(x: i64, y: i64) -> i64
    fn tag(prefix: str, n: i64) -> str
    fn flag(x: i64) -> bool
    fn scale(x: f64) -> f64
    fn make_pair(a: i64, b: str) -> Pair
    fn note(msg: str)
}

effect Count {
    fn next() -> i64
    fn peek() -> i64
}

effect Log {
    fn info(msg: str)
    fn warn(msg: str)
}

effect Fail {
    abort fn fail(code: i64) -> never
}

effect FailStr {
    abort fn raise(msg: str) -> Never
}

effect FailF64 {
    abort fn bail(v: f64) -> never
}

effect FailBool {
    abort fn stop(ok: bool) -> never
}

effect FailPair {
    abort fn halt(p: Pair) -> never
}

effect Check {
    fn check(x: i64) -> i64
}

effect OuterFail {
    abort fn boom(code: i64) -> never
}

// Named reusable handlers
handler ConstAsk for Ask {
    fn ask() -> i64 { 41 }
}

handler OffsetAsk(base: i64) for Ask {
    fn ask() -> i64 { base + 1 }
}

handler Ask.Fixed(v: i64) for Ask {
    fn ask() -> i64 { v }
}

handler Ask.Doubled for Ask with Ask {
    fn ask() -> i64 { Ask.ask() * 2 }
}

handler Counter(start: i64) for Count {
    var cur: i64 = start
    fn next() -> i64 {
        cur += 1
        cur
    }
    fn peek() -> i64 { cur }
}

handler MutCounter(mut n: i64) for Count {
    fn next() -> i64 {
        n += 1
        n
    }
    fn peek() -> i64 { n }
}

handler FallbackOnFail(base: i64) for Fail {
    abort fn fail(code: i64) -> i64 {
        base + code
    }
}

// ---------------------------------------------------------------------------
// Effectful & Pure Helper Functions
// ---------------------------------------------------------------------------

static mut g_trace: str = ""

fn work() -> i64 with Ask {
    Ask.ask() + 1
}

// Pure function calling effectful `work()` inside `handle` / `with`
fn pure_inline_ask() -> i64 {
    handle { work() } with Ask {
        fn ask() -> i64 { 41 }
    }
}

fn pure_named_ask() -> i64 {
    with ConstAsk { work() }
}

fn early_return_with_override(flag: bool) -> i64 with Ask {
    handle {
        if flag {
            return Ask.ask()
        }
        Ask.ask() + 100
    } with Ask {
        fn ask() -> i64 { 999 }
    }
}

fn fail_level3(x: i64) -> i64 with Fail {
    defer { g_trace += "L3," }
    if x < 0 {
        Fail.fail(-x)
    }
    x * 2
}

fn fail_level2(x: i64) -> i64 with Fail {
    defer { g_trace += "L2," }
    fail_level3(x) + 1
}

fn fail_level1(x: i64) -> i64 with Fail {
    defer { g_trace += "L1," }
    fail_level2(x) + 10
}

fn check_pipeline(a: i64, b: i64) -> i64 with Check {
    defer { g_trace += "pipe," }
    let x = Check.check(a)
    let y = Check.check(b)
    x + y
}

fn rec_abort_test(depth: i64) -> i64 {
    handle {
        if depth == 0 {
            Fail.fail(7)
        }
        rec_abort_test(depth - 1) + 100
    } with Fail {
        abort fn fail(code: i64) -> i64 {
            code + depth * 10
        }
    }
}

fn may_throw_user_err(boom: bool) -> i64 throws i64 with Fail {
    if boom { throw 55 }
    Fail.fail(9)
}

fn load_cfg() -> str with fs.Read {
    fs.read_text("cfg.txt")
}

fn save_and_load_cfg(val: str) -> str with fs.Read + fs.Write {
    let _ = fs.write_text("cfg.txt", val)
    load_cfg()
}

// Pure function testing `fs.Read` + `fs.Write` entirely in memory!
fn pure_unit_test_cfg() -> str {
    with MemFs.new() {
        save_and_load_cfg("mode=pure-test")
    }
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "inline handle with single, rich multi-op, and multiple with clauses" {
    assert(pure_inline_ask() == 42)

    // Expression body syntax + omitted param types
    let r_expr = handle work() with Ask {
        fn ask() -> i64 = 99
    }
    assert(r_expr == 100)

    // Rich multi-op effect covering i64, str, bool, f64, struct, and void
    var notes = StrVec.new()
    let summary: str = handle {
        let s = RichOps.add(15, 27)
        let t = RichOps.tag("v", s)
        let ok = RichOps.flag(s)
        let f = RichOps.scale(3.5)
        let p = RichOps.make_pair(s, t)
        RichOps.note("first")
        RichOps.note("second")
        assert(ok)
        assert(f == 7.0)
        assert(p.a == 42 && p.b == "v42")
        p.b
    } with RichOps {
        fn add(x, y) -> i64 { x + y }
        fn tag(prefix: str, n: i64) -> str { prefix + str.from_i64(n) }
        fn flag(x: i64) -> bool { x > 0 }
        fn scale(x: f64) -> f64 { x * 2.0 }
        fn make_pair(a: i64, b: str) -> Pair { Pair { a: a, b: str.concat(b, "") } }
        fn note(msg: str) { notes.push(msg) }
    }
    assert(summary == "v42")
    assert(notes.len() == 2)
    assert(notes.get(0) == "first")
    assert(notes.get(1) == "second")

    // Multiple `with` clauses on a single `handle`
    let multi = handle {
        let a = Ask.ask()
        let c1 = Count.next()
        let c2 = Count.next()
        a + c1 + c2
    } with Ask {
        fn ask() -> i64 { 100 }
    } with Count {
        var n: i64 = 0
        fn next() -> i64 { n += 1; n }
        fn peek() -> i64 { n }
    }
    assert(multi == 103)
}

test "named reusable handlers, parameterized stateful handlers, dotted names, and built-in with coexistence" {
    assert(pure_named_ask() == 42)
    assert(with OffsetAsk(40) { work() } == 42)
    assert(with Ask.Fixed(88) { Ask.ask() } == 88)
    assert(handle { work() } with ConstAsk == 42)
    assert(handle { work() } with OffsetAsk(10) == 12)

    // Stateful named handler with `var` state
    let c_res = with Counter(10) {
        let a = Count.next()
        let b = Count.next()
        let p = Count.peek()
        a * 100 + b * 10 + p
    }
    assert(c_res == 11 * 100 + 12 * 10 + 12)

    // Stateful named handler mutating its own `mut` parameter
    let m_res = with MutCounter(5) {
        let x = Count.next()
        let y = Count.next()
        x + y + Count.peek()
    }
    assert(m_res == 6 + 7 + 7)

    // Multiple handlers in one `with` block + mixing with built-in `Arena.new()` & `task.deterministic`
    let combined = with Arena.new(), ConstAsk, Counter(20) {
        Ask.ask() + Count.next() + Count.next()
    }
    assert(combined == 41 + 21 + 22)

    // Existing built-in `with Arena.new()` and `with task.deterministic(seed: 0)` remain 100% intact
    let det_ok = with task.deterministic(seed: 0) {
        with Arena.new() {
            var v = Vec.new()
            v.push(10)
            v.push(32)
            v[0] + v[1]
        }
    }
    assert(det_ok == 42)
}

test "nested handlers override, restore on normal/early return, and support middleware forwarding" {
    // Nested override + restoration
    let r = handle {
        let a = Ask.ask()
        let inner = handle {
            Ask.ask()
        } with Ask {
            fn ask() -> i64 { 20 }
        }
        let b = Ask.ask()
        // Early return inside nested override must STILL restore outer handler via `defer`!
        let early = early_return_with_override(true)
        let c = Ask.ask()
        assert(a == 10 && inner == 20 && b == 10 && early == 999 && c == 10)
        a + inner + b + c
    } with Ask {
        fn ask() -> i64 { 10 }
    }
    assert(r == 50)

    // Nested stateful named handlers have isolated states and restore outer cleanly
    let nested_cnt = with Counter(100) {
        let o1 = Count.next() // 101
        let inner = with Counter(0) {
            let i1 = Count.next() // 1
            let i2 = Count.next() // 2
            i1 + i2
        }
        let o2 = Count.next() // 102
        assert(o1 == 101 && inner == 3 && o2 == 102)
        o1 + inner + o2
    }
    assert(nested_cnt == 206)

    // Middleware forwarding handler (`Ask.Doubled` calls outer `Ask.ask()`)
    let mw = with Ask.Fixed(21) {
        with Ask.Doubled {
            Ask.ask()
        }
    }
    assert(mw == 42)

    // Partial handler forwarding omitted operations to outer handler
    var seen = StrVec.new()
    handle {
        handle {
            Log.info("hello")
            Log.warn("careful")
        } with Log {
            // Only overrides `info`; `warn` automatically forwards to outer handler!
            fn info(msg: str) {
                seen.push("INNER:" + msg)
            }
        }
    } with Log {
        fn info(msg: str) { seen.push("OUTER_I:" + msg) }
        fn warn(msg: str) { seen.push("OUTER_W:" + msg) }
    }
    assert(seen.len() == 2)
    assert(seen.get(0) == "INNER:hello")
    assert(seen.get(1) == "OUTER_W:careful")
}

test "stateful capturing inline handlers mutate outer locals across multiple calls" {
    var count: i64 = 0
    var acc: str = ""
    var sum_f: f64 = 0.0
    var tripped: bool = false
    var log = StrVec.new()

    let r = handle {
        count += 10
        let a = RichOps.add(1, 2)
        let _ = RichOps.scale(2.5)
        let _ = RichOps.flag(1)
        RichOps.note("alpha")
        RichOps.note("beta")
        count + a
    } with RichOps {
        fn add(x: i64, y: i64) -> i64 {
            count += x + y
            count
        }
        fn tag(prefix: str, n: i64) -> str { str.concat(prefix, "") }
        fn flag(x: i64) -> bool {
            tripped = x > 0
            tripped
        }
        fn scale(x: f64) -> f64 {
            sum_f += x
            sum_f
        }
        fn make_pair(a: i64, b: str) -> Pair { Pair { a: a, b: str.concat(b, "") } }
        fn note(msg: str) {
            if acc.len() > 0 { acc += "," }
            acc += msg
            log.push(msg)
        }
    }
    // count started 0, +=10 in body -> 10, +=3 in add -> 13, add returned 13, body returned 13+13 = 26
    assert(r == 26)
    assert(count == 13)
    assert(acc == "alpha,beta")
    assert(sum_f == 2.5)
    assert(tripped)
    assert(log.len() == 2 && log.get(0) == "alpha" && log.get(1) == "beta")

    // Nested handlers mutating the SAME outer `var`
    var n: i64 = 1
    handle {
        let _ = Ask.ask() // +10 -> 11
        handle {
            let _ = Ask.ask() // +100 -> 111
        } with Ask {
            fn ask() -> i64 { n += 100; n }
        }
        let _ = Ask.ask() // +10 -> 121
    } with Ask {
        fn ask() -> i64 { n += 10; n }
    }
    assert(n == 121)
}

test "abort early-exit unwinding runs defers LIFO, restores handlers, and supports all return types" {
    // 1. Multi-frame unwinding with `defer`s at every level
    g_trace = ""
    let ok_r = handle {
        defer { g_trace += "BODY," }
        fail_level1(5)
    } with Fail {
        abort fn fail(code: i64) -> i64 { code * 10 }
    }
    assert(ok_r == 21)
    assert(g_trace == "L3,L2,L1,BODY,")

    g_trace = ""
    let ab_r = handle {
        defer { g_trace += "BODY," }
        fail_level1(-4)
    } with Fail {
        abort fn fail(code: i64) -> i64 {
            if code == 0 { return -1 }
            code * 10
        }
    }
    assert(ab_r == 40)
    assert(g_trace == "L3,L2,L1,BODY,")

    // Early `return` inside `abort fn`
    let early_ab = handle {
        Fail.fail(0)
    } with Fail {
        abort fn fail(code: i64) -> i64 {
            if code == 0 { return -77 }
            code
        }
    }
    assert(early_ab == -77)

    // 2. Conditional `abort(val)` inside a normal (non-abort) handler method
    g_trace = ""
    let chk_ok = handle {
        check_pipeline(3, 4)
    } with Check {
        fn check(x: i64) -> i64 {
            if x < 0 { abort(x * 100) }
            x + 1
        }
    }
    assert(chk_ok == 9)
    assert(g_trace == "pipe,")

    g_trace = ""
    let chk_ab = handle {
        defer { g_trace += "outer," }
        check_pipeline(3, -2)
    } with Check {
        fn check(x: i64) -> i64 {
            if x < 0 { abort(x * 100) }
            x + 1
        }
    }
    assert(chk_ab == -200)
    assert(g_trace == "pipe,outer,")

    // 3. Abort returning str, f64, bool, and struct (with full type inference — no `: T` needed!)
    let s_ab = handle {
        FailStr.raise("disk_full")
    } with FailStr {
        abort fn raise(msg: str) -> str { "ERR:" + msg }
    }
    assert(s_ab == "ERR:disk_full")

    let f_ab = handle {
        FailF64.bail(3.25)
    } with FailF64 {
        abort fn bail(v: f64) -> f64 { v * 2.0 }
    }
    assert(f_ab == 6.5)

    let b_ab = handle {
        FailBool.stop(true)
    } with FailBool {
        abort fn stop(ok: bool) -> bool { ok }
    }
    assert(b_ab)

    // Conditional `abort expr` syntax (without parens)
    let bare_ab = handle {
        check_pipeline(1, -5)
    } with Check {
        fn check(x: i64) -> i64 {
            if x < 0 { abort x * 10 }
            x + 1
        }
    }
    assert(bare_ab == -50)

    let p_ab = handle {
        FailPair.halt(Pair { a: 9, b: "halted" })
    } with FailPair {
        abort fn halt(p: Pair) -> Pair { Pair { a: p.a + 1, b: p.b } }
    }
    assert(p_ab.a == 10 && p_ab.b == "halted")

    // 4. Named `abort` handler
    let named_ab = with FallbackOnFail(100) {
        fail_level1(-7)
    }
    assert(named_ab == 107)

    // 5. Targeted unwinding past inner `handle` + restoring inner `Ask` handler on unwind!
    g_trace = ""
    let nested_ab = with Ask.Fixed(1) {
        let res = handle {
            handle {
                defer { g_trace += "INNER_BODY," }
                assert(Ask.ask() == 2)
                OuterFail.boom(8)
            } with Ask {
                fn ask() -> i64 { 2 }
            }
        } with OuterFail {
            abort fn boom(code: i64) -> i64 { code * 100 }
        }
        // Inner `Ask` (=2) MUST have been popped during unwind!
        assert(Ask.ask() == 1)
        res
    }
    assert(nested_ab == 800)
    assert(g_trace == "INNER_BODY,")

    // 6. Recursive `handle` distinguishes inner vs outer instance cleanly
    assert(rec_abort_test(3) == 7 + 100 + 100 + 100)

    // 7. Outer mutated `var` is written back even on `abort` exit!
    var before_abort: i64 = 0
    let ab_mut = handle {
        before_abort += 5
        Fail.fail(3)
    } with Fail {
        abort fn fail(code: i64) -> i64 {
            before_abort += code
            before_abort * 2
        }
    }
    assert(before_abort == 8)
    assert(ab_mut == 16)

    // 8. User `throw`/`catch` coexists cleanly with effect `abort`!
    let mixed_user_throw = handle {
        may_throw_user_err(true) catch e { e + 1 }
    } with Fail {
        abort fn fail(code: i64) -> i64 { code * 100 }
    }
    assert(mixed_user_throw == 56)

    let mixed_eff_abort = handle {
        may_throw_user_err(false) catch e { e + 1 }
    } with Fail {
        abort fn fail(code: i64) -> i64 { code * 100 }
    }
    assert(mixed_eff_abort == 900)
}

test "thread-safe isolated scoped handlers across concurrent threads" {
    var t1 = thread.spawn(|| -> i64 {
        with Ask.Fixed(11) {
            var acc: i64 = 0
            var i: i64 = 0
            while i < 200 {
                acc += work()
                i += 1
            }
            acc
        }
    })
    var t2 = thread.spawn(|| -> i64 {
        with Ask.Fixed(29) {
            var acc: i64 = 0
            var i: i64 = 0
            while i < 200 {
                acc += work()
                i += 1
            }
            acc
        }
    })
    let r1 = t1.join()
    let r2 = t2.join()
    assert(r1 == 200 * 12)
    assert(r2 == 200 * 30)
}

test "Blood-style MemFs service substitution mocks fs.Read and fs.Write purely in memory" {
    // Pure function calling `fs.read_text` + `fs.write_text` via `with MemFs.new()`
    assert(pure_unit_test_cfg() == "mode=pure-test")

    // Verify disk was NEVER touched!
    assert(!fs.exists("__grace_memfs_virtual_never_on_disk_cfg.txt"))

    // Full in-memory filesystem lifecycle inside `with MemFs.new()`
    with MemFs.new() {
        let p = "__grace_memfs_virtual_never_on_disk_cfg.txt"
        assert(!fs.exists(p))
        assert(!fs.is_file(p))
        assert(fs.file_size(p) == -1)

        assert(fs.write_text(p, "line1\n"))
        assert(fs.exists(p))
        assert(fs.is_file(p))
        assert(fs.file_size(p) == 6)
        assert(fs.read_text(p) == "line1\n")

        assert(fs.append_text(p, "line2\n"))
        let lines = fs.read_lines(p)
        assert(lines.len() == 2)
        assert(lines.get(0) == "line1")
        assert(lines.get(1) == "line2")

        assert(fs.copy_file(p, "copy.txt"))
        assert(fs.read_text("copy.txt") == "line1\nline2\n")
        assert(fs.rename("copy.txt", "moved.txt"))
        assert(!fs.exists("copy.txt"))
        assert(fs.exists("moved.txt"))

        assert(fs.write_bytes("bin.txt", Bytes.from_str("hello-bytes")))
        assert(fs.read_bytes("bin.txt").to_str() == "hello-bytes")

        assert(fs.remove(p))
        assert(!fs.exists(p))
    }
    assert(!fs.exists("__grace_memfs_virtual_never_on_disk_cfg.txt"))

    // Pre-populated `MemFs` instance + post-scope inspection
    var mfs = MemFs.new()
    mfs.set("cfg.txt", "port=8080")
    with mfs {
        assert(load_cfg() == "port=8080")
        assert(fs.write_text("out.txt", "generated"))
    }
    assert(mfs.exists("out.txt"))
    assert(mfs.get("out.txt") == "generated")

    // Shorthand forms: `with fs.MemFs`, `with fs.memory()`, `with MemFs` + nested isolation
    with fs.MemFs {
        assert(fs.write_text("cfg.txt", "outer"))
        assert(load_cfg() == "outer")
        with fs.memory() {
            assert(!fs.exists("cfg.txt"))
            assert(fs.write_text("cfg.txt", "inner"))
            assert(load_cfg() == "inner")
        }
        // Outer MemFs cleanly restored!
        assert(load_cfg() == "outer")
    }

    with MemFs {
        assert(!fs.exists("cfg.txt"))
        assert(fs.write_text("cfg.txt", "bare"))
        assert(load_cfg() == "bare")
    }

    // Abort unwinding inside `with MemFs.new()` cleanly pops MemFs via `defer`!
    let memfs_ab = handle {
        with MemFs.new() {
            let _ = fs.write_text("__grace_memfs_unwind_probe.txt", "ephemeral")
            assert(fs.exists("__grace_memfs_unwind_probe.txt"))
            Fail.fail(77)
        }
    } with Fail {
        abort fn fail(code: i64) -> i64 { code }
    }
    assert(memfs_ab == 77)
    // MemFs MUST have been popped on unwind, so probe file does not exist!
    assert(!fs.exists("__grace_memfs_unwind_probe.txt"))
}

test "MemFs works without importing std.memfs and has zero overhead when unused" {
    let gbin = sys.env("GRACE_TEST_BIN") ?? "./build/grace"
    let base = fs.make_temp_dir("grace_memfs_sub_")
    defer { let _ = fs.remove_all(base) }

    // 1. Standalone program using `with fs.MemFs` and `with MemFs.new()` with only `use std.fs`
    let p_mfs = fs.path_join(base, "use_memfs.grace")
    assert(fs.write_text(p_mfs,
        "use std.fs\n" +
        "fn load_cfg() -> str with fs.Read { fs.read_text(\"cfg.txt\") }\n" +
        "fn main() {\n" +
        "    with fs.MemFs {\n" +
        "        let _ = fs.write_text(\"cfg.txt\", \"ok-auto\")\n" +
        "        assert(load_cfg() == \"ok-auto\")\n" +
        "    }\n" +
        "    with MemFs.new() {\n" +
        "        assert(!fs.exists(\"cfg.txt\"))\n" +
        "        let _ = fs.write_text(\"cfg.txt\", \"ok-new\")\n" +
        "        assert(load_cfg() == \"ok-new\")\n" +
        "    }\n" +
        "}\n"
    ))
    var run_argv = StrVec.new()
    run_argv.push(gbin)
    run_argv.push("run")
    run_argv.push(p_mfs)
    assert(sys.exec_capture(run_argv) == 0)

    // 2. Program using `std.fs` WITHOUT `MemFs` has ZERO `memfs` references in emitted MIR
    let p_plain = fs.path_join(base, "plain_fs.grace")
    let p_mir = fs.path_join(base, "plain_fs.mir")
    assert(fs.write_text(p_plain,
        "use std.fs\n" +
        "fn main() {\n" +
        "    let _ = fs.exists(\"/nonexistent_grace_probe\")\n" +
        "}\n"
    ))
    var mir_argv = StrVec.new()
    mir_argv.push(gbin)
    mir_argv.push("build")
    mir_argv.push("--emit-mir")
    mir_argv.push(p_plain)
    mir_argv.push("-o")
    mir_argv.push(p_mir)
    assert(sys.exec_capture(mir_argv) == 0)
    let mir_txt = fs.read_text(p_mir)
    assert(!mir_txt.contains("memfs_is_active"))
    assert(!mir_txt.contains("eff_rt_"))
}

test "unhandled user effect is rejected statically by grace check" {
    let gbin = sys.env("GRACE_TEST_BIN") ?? "./build/grace"
    let tmp = fs.path_join(sys.temp_dir(), "grace_eff_neg_" + str.from_i64(sys.pid()) + ".grace")
    defer { let _ = fs.remove(tmp) }
    assert(fs.write_text(tmp,
        "effect Secret { fn get() -> i64 }\n" +
        "fn bad_pure() -> i64 { Secret.get() }\n" +
        "fn main() {}\n"
    ))
    var argv = StrVec.new()
    argv.push(gbin)
    argv.push("check")
    argv.push(tmp)
    let rc = sys.exec_capture(argv)
    let err = sys.last_stderr()
    assert(rc != 0)
    assert(err.contains("unhandled_effect"))
}
