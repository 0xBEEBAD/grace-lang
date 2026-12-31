// Comprehensive tests for Grace's redesigned synchronization & concurrency layer:
// - Data-protecting Mutex[T], RwLock[T], LockGuard[T], ReadGuard[T], WriteGuard[T]
// - Atomic WriteGuard.downgrade(), timed lock/condvar/semaphore/channel waits
// - Shared[T] atomic reference counting + recursive RAII drop
// - Generic Channel[T] over scalars, strings, structs, and droppable Vecs
// - thread.scope scoped threads safely borrowing stack locks
// - Cooperative fiber-aware locks & channels under `with task.deterministic(seed)`
// - Compile-time safety checks: read-only ref enforcement, ctl-under-lock ban,
//   unused `must` guard detection, and `!Send` guard/ref capture rejection.

use std.fs
use std.str
use std.sys
use std.thread
use std.sync.{
    AtomicI64, AtomicBool, RawMutex, RawRwLock,
    Mutex, LockGuard, RwLock, ReadGuard, WriteGuard,
    Shared, Channel, RecvError, Condvar, Barrier, Once, Semaphore,
}

struct Counter {
    pub total: i64,
    pub steps: i64,
}

struct Msg {
    pub id: i64,
    pub tag: str,
}

struct GateState {
    pub open: bool,
    pub count: i64,
}

fn check_must_fail(gbin: str, tag: str, src: str, expected_err: str) -> bool with fs.Write + fs.Read {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_sync_chk_", str.concat(tag, ".grace")))
    let _ = fs.write_text(fpath, src)
    var argv = StrVec.with_capacity(3)
    argv.push(gbin)
    argv.push("check")
    argv.push(fpath)
    let rc = sys.exec_capture(argv)
    let out = sys.last_stderr()
    let _ = fs.remove(fpath)
    if rc == 0 {
        eprintln(str.concat("FAIL [", str.concat(tag, str.concat("]: expected compile error `", str.concat(expected_err, "`, but check succeeded!")))))
        return false
    }
    if !str.contains(out, expected_err) {
        eprintln(str.concat("FAIL [", str.concat(tag, str.concat("]: expected `", str.concat(expected_err, str.concat("`, got:\n", out))))))
        return false
    }
    true
}

test "Mutex[T] protects scalars, floats, strings, Vecs and structs with closure and guard APIs" {
    // 1. Scalar i64 with returning and void closures
    let mi = Mutex[i64].new(10)
    mi.with_lock(|mut x| { x += 5 })
    assert mi.with_lock(|x| x * 2) == 30
    assert mi.try_with_lock(|mut x| { x += 7 })
    assert mi.replace(100) == 22
    mi.set(55)
    assert mi.into_inner() == 55

    // 2. f64 and str
    let mf = Mutex[f64].new(1.5)
    mf.with_lock(|mut x| { x = x + 2.25 })
    assert mf.with_lock(|x| x) == 3.75

    let ms = Mutex[str].new("hello")
    ms.with_lock(|mut s| { s = "world" })
    assert ms.with_lock(|s| str.eq(s, "world"))

    // 3. Container Vec[i64] mutated in place & dropped on scope exit
    let mv = Mutex[Vec[i64]].new(Vec[i64].new())
    mv.with_lock(|mut v| {
        v.push(10)
        v.push(20)
        v.push(30)
    })
    assert mv.with_lock(|v| v.len() + v[2]) == 33

    // 4. Custom struct + lexical RAII LockGuard + explicit early unlock + timed try_lock_ns
    let mc = Mutex[Counter].new(Counter { total: 0, steps: 0 })
    {
        var g = mc.lock()
        assert g.is_locked()
        var fail_g = mc.try_lock()
        assert !fail_g.is_locked()
        var timed_g = mc.try_lock_ns(2_000_000)
        assert !timed_g.is_locked()
        let &c_ro = g.get()
        assert c_ro.total == 0
        var &c_rw = mut g.get_mut()
        c_rw.total = 42
        c_rw.steps = 3
        g.unlock()
        assert !g.is_locked()
        // Now immediately re-acquirable in same scope!
        var g2 = mc.try_lock()
        assert g2.is_locked()
        assert g2.get().total == 42 && g2.get().steps == 3
    }
    assert mc.with_lock(|c| c.total + c.steps) == 45
}

fn failing_critical(m: Mutex[i64]) -> i64 throws str {
    m.with_lock(|mut x| {
        x += 10
        x
    })
}

fn throw_inside_guard(m: Mutex[i64]) -> i64 throws str {
    var g = m.lock()
    g.set(99)
    throw "boom"
}

test "Mutex[T] unlocks cleanly on thrown errors without poisoning" {
    let m = Mutex[i64].new(1)
    let r = throw_inside_guard(m) catch _ => -1
    assert r == -1
    // Lock must be unlocked and non-poisoned after throw!
    var g = m.try_lock()
    assert g.is_locked()
    assert g.get() == 99
    g.unlock()
    let r2 = failing_critical(m) catch _ => 0
    assert r2 == 109
}

test "RwLock[T] supports concurrent reads, serialized writes, timed waits and atomic downgrade" {
    let rw = RwLock[i64].new(7)
    assert rw.read(|x| x * 3) == 21
    rw.write(|mut x| { x += 5 })
    assert rw.read(|x| x) == 12
    assert rw.try_read(|x| { assert x == 12 })
    assert rw.try_write(|mut x| { x = 20 })
    assert rw.read(|x| x) == 20

    // Atomic WriteGuard.downgrade(): write -> read without releasing
    {
        var wg = rw.write_lock()
        assert wg.is_locked()
        var fail_r = rw.try_read_lock()
        assert !fail_r.is_locked()
        wg.set(77)
        var rg = wg.downgrade()
        assert !wg.is_locked() && rg.is_locked()
        assert rg.get() == 77
        // Concurrent readers are admitted immediately after downgrade, writers stay blocked!
        var rg2 = rw.try_read_lock()
        assert rg2.is_locked() && rg2.get() == 77
        var fail_w = rw.try_write_lock()
        assert !fail_w.is_locked()
    }

    // Writer timeout must clean up RW_WRITER_WAIT_BIT so subsequent readers never starve!
    let r1 = rw.read_lock()
    assert r1.is_locked()
    let timed_w = rw.try_write_lock_ns(2_000_000)
    assert !timed_w.is_locked()
    let r2 = rw.try_read_lock()
    assert r2.is_locked() && r2.get() == 77
}

test "Condvar wait, wait_while and wait_timeout_ns enforce LockGuard holding" {
    let mu = Mutex[GateState].new(GateState { open: false, count: 0 })
    let cv = Condvar.new()

    // Timeout while predicate remains false
    {
        var g = mu.lock()
        assert cv.wait_timeout_ns(mut g, 2_000_000)
        assert g.is_locked()
    }

    // Multi-thread broadcast with wait_while
    thread.scope(|s| {
        var i = 0
        while i < 3 {
            assert s.spawn(|| {
                var g = mu.lock()
                cv.wait_while(mut g, |st| !st.open)
                var &st = mut g.get_mut()
                st.count += 1
            })
            i += 1
        }
        thread.sleep_ns(3_000_000)
        mu.with_lock(|mut st| { st.open = true })
        cv.notify_all()
    })
    assert mu.with_lock(|st| st.count) == 3
}

test "Shared[T] manages atomic reference counts across detached threads" {
    let shared_m = Shared[Mutex[i64]].new(Mutex[i64].new(0))
    assert shared_m.strong_count() == 1
    let c1 = shared_m.clone()
    let c2 = shared_m.clone()
    assert shared_m.strong_count() == 3

    var t1 = thread.spawn(|| {
        var i = 0
        while i < 2000 {
            c1.get().with_lock(|mut x| { x += 1 })
            i += 1
        }
        1
    })
    var t2 = thread.spawn(|| {
        var i = 0
        while i < 2000 {
            c2.get().with_lock(|mut x| { x += 1 })
            i += 1
        }
        1
    })
    assert t1.is_valid() && t2.is_valid()
    assert t1.join() + t2.join() == 2
    assert shared_m.get().with_lock(|x| x) == 4000

    // Shared[RwLock[Vec[i64]]] drops cleanly when last clone leaves inner scope
    {
        let sv = Shared[RwLock[Vec[i64]]].new(RwLock[Vec[i64]].new(Vec[i64].new()))
        let sv2 = sv.clone()
        assert sv.strong_count() == 2
        sv2.get().write(|mut v| { v.push(11); v.push(22) })
        assert sv.get().read(|v| v[0] + v[1]) == 33
    }
}

test "Channel[T] passes typed structs, strings, timeouts and drops buffered containers" {
    // 1. Typed struct channel across scoped producer/consumer threads
    let ch = Channel[Msg].new(4)
    assert ch.capacity() == 4 && !ch.is_closed()
    let sum = Mutex[i64].new(0)
    thread.scope(|s| {
        assert s.spawn(|| {
            var i = 1
            while i <= 50 {
                assert ch.send(Msg { id: i, tag: "ok" })
                i += 1
            }
            ch.close()
        })
        assert s.spawn(|| {
            var acc: i64 = 0
            while true {
                let msg = ch.recv() catch _ => break
                assert str.eq(msg.tag, "ok")
                acc += msg.id
            }
            sum.with_lock(|mut v| { v += acc })
        })
    })
    assert ch.is_closed()
    assert sum.with_lock(|v| v) == 1275

    // 2. Timeouts and distinct error cases on full and empty channels
    let tiny = Channel[i64].new(1)
    let t_out = tiny.recv_timeout_ns(2_000_000) catch e => {
        assert e == RecvError.Timeout
        -1
    }
    assert t_out == -1
    assert tiny.try_send(42)
    assert !tiny.send_timeout_ns(99, 2_000_000)
    let got42 = tiny.recv_timeout_ns(5_000_000) catch _ => -1
    assert got42 == 42
    tiny.close()
    let c_err = tiny.try_recv() catch e => {
        assert e == RecvError.Closed
        -2
    }
    assert c_err == -2

    // 3. Passing & dropping owned Vecs across Channel[Vec[i64]] without leak or double free
    {
        let vch = Channel[Vec[i64]].new(4)
        var v1 = Vec[i64].new()
        v1.push(11)
        v1.push(22)
        var v2 = Vec[i64].new()
        v2.push(33)
        assert vch.try_send(take v1)
        assert vch.try_send(take v2)
        let got = vch.recv() catch _ => Vec[i64].new()
        assert got.len() == 2 && got[0] == 11 && got[1] == 22
        // v2 remains buffered and is freed by Channel.__drop!
    }
}

test "thread.scope safely borrows stack Mutex[T] and RwLock[T] and supports nested spawns" {
    let counter = Mutex[i64].new(0)
    let log = RwLock[Vec[i64]].new(Vec[i64].new())
    let once = Once.new()
    let init_calls = AtomicI64.new(0)
    assert !once.is_completed()

    let sem = Semaphore.new(1)
    assert sem.try_acquire()
    assert !sem.try_acquire()
    assert !sem.try_acquire_ns(2_000_000)
    sem.release()
    assert sem.try_acquire_ns(5_000_000)
    sem.release()

    thread.scope(|s| {
        var t = 0
        while t < 4 {
            let tid = t
            assert s.spawn(|| {
                once.call_once(|| { let _ = init_calls.fetch_add(1) })
                var k = 0
                while k < 500 {
                    counter.with_lock(|mut n| { n += 1 })
                    k += 1
                }
                log.write(|mut v| { v.push(tid) })
                if tid == 0 {
                    assert s.spawn(|| {
                        counter.with_lock(|mut n| { n += 100 })
                    })
                }
            })
            t += 1
        }
    })
    assert once.is_completed() && init_calls.load() == 1
    assert counter.with_lock(|n| n) == 2100
    assert log.read(|v| v.len()) == 4
}

fn sim_mutex_handoff() -> i64 with task.Async + Clock {
    let m = Mutex[i64].new(0)
    task.race(
        {
            var g = m.lock()
            task.sleep(10.ms)
            g.set(42)
            g.unlock()
            task.sleep(50.ms)
            1
        },
        {
            // Fiber 1 blocks cooperatively on `m.lock()` instead of deadlocking the OS thread!
            task.sleep(1.ms)
            var g = m.lock()
            g.get()
        },
    )
}

fn sim_channel_race() -> i64 with task.Async + Clock {
    let ch = Channel[i64].new(1)
    task.race(
        {
            task.sleep(7.ms)
            let _ = ch.send(123)
            task.sleep(50.ms)
            0
        },
        {
            ch.recv_or(-1)
        },
    )
}

fn sim_timed_lock_timeout() -> i64 with task.Async + Clock {
    let m = Mutex[i64].new(1)
    task.race(
        {
            var g = m.lock()
            task.sleep(20.ms)
            g.unlock()
            99
        },
        {
            task.sleep(2.ms)
            var g = m.try_lock_ns(5.ms)
            if g.is_locked() { 1 } else { 77 }
        },
    )
}

test "deterministic simulation runs Mutex, Channel and timed waits cooperatively in virtual time" {
    with task.deterministic(seed: 42) {
        assert sim_mutex_handoff() == 42
        assert Clock.now() == 10.ms
    }
    with task.deterministic(seed: 42) {
        assert sim_channel_race() == 123
        assert Clock.now() == 7.ms
    }
    with task.deterministic(seed: 42) {
        assert sim_timed_lock_timeout() == 77
        assert Clock.now() == 7.ms
    }
}

test "compile-time safety: RwLock.read immutability, ctl-under-lock ban, unused must guard, and !Send capture" {
    let gbin = if sys.has_env("GRACE_TEST_BIN") { sys.env("GRACE_TEST_BIN") } else { "./build/grace" }

    // 1. Mutating value inside RwLock.read(|x| ...)
    assert check_must_fail(
        gbin, "rw_read_mut",
        "use std.sync.{RwLock}\nfn main() -> i64 { let rw = RwLock[i64].new(1); rw.read(|x| { x += 1 }); 0 }\n",
        "cannot_mutate_ref"
    )

    // 2. Requesting `|mut x|` in RwLock.read
    assert check_must_fail(
        gbin, "rw_read_mut_param",
        "use std.sync.{RwLock}\nfn main() -> i64 { let rw = RwLock[i64].new(1); rw.read(|mut x| { x += 1 }); 0 }\n",
        "cannot_mutate_ref"
    )

    // 3. Calling task.sleep inside Mutex.with_lock
    assert check_must_fail(
        gbin, "mutex_ctl_sleep",
        "use std.sync.{Mutex}\nfn f() with task.Async { let m = Mutex[i64].new(1); m.with_lock(|mut x| { task.sleep(1.ms); x += 1 }) }\nfn main() -> i64 { 0 }\n",
        "cannot_suspend_under_lock"
    )

    // 4. Calling task.sleep inside RwLock.write
    assert check_must_fail(
        gbin, "rw_ctl_sleep",
        "use std.sync.{RwLock}\nfn f() with task.Async { let rw = RwLock[i64].new(1); rw.write(|mut x| { task.sleep(1.ms); x += 1 }) }\nfn main() -> i64 { 0 }\n",
        "cannot_suspend_under_lock"
    )

    // 5. Calling a user-defined `ctl fn` effect inside Mutex.with_lock
    assert check_must_fail(
        gbin, "mutex_user_ctl",
        "use std.sync.{Mutex}\neffect Pause { ctl fn pause() }\nfn f() with Pause { let m = Mutex[i64].new(1); m.with_lock(|mut x| { Pause.pause(); x += 1 }) }\nfn main() -> i64 { 0 }\n",
        "cannot_suspend_under_lock"
    )

    // 6. Discarding `must` LockGuard from m.lock()
    assert check_must_fail(
        gbin, "unused_lock_guard",
        "use std.sync.{Mutex}\nfn main() -> i64 { let m = Mutex[i64].new(1); m.lock(); 0 }\n",
        "unused_must"
    )

    // 7. Discarding `must` ReadGuard from rw.read_lock()
    assert check_must_fail(
        gbin, "unused_read_guard",
        "use std.sync.{RwLock}\nfn main() -> i64 { let rw = RwLock[i64].new(1); rw.read_lock(); 0 }\n",
        "unused_must"
    )

    // 8. Capturing !Send LockGuard into non-scoped thread.spawn
    assert check_must_fail(
        gbin, "send_lock_guard",
        "use std.sync.{Mutex}\nuse std.thread\nfn main() -> i64 { let m = Mutex[i64].new(1); var g = m.lock(); var t = thread.spawn(|| { g.get() }); t.join() }\n",
        "non_send_capture"
    )

    // 9. Capturing !Send ReadGuard into non-scoped thread.spawn
    assert check_must_fail(
        gbin, "send_read_guard",
        "use std.sync.{RwLock}\nuse std.thread\nfn main() -> i64 { let rw = RwLock[i64].new(1); var g = rw.read_lock(); var t = thread.spawn(|| { g.get() }); t.join() }\n",
        "non_send_capture"
    )

    // 10. Capturing borrowed local reference into non-scoped thread.spawn
    assert check_must_fail(
        gbin, "send_local_ref",
        "use std.thread\nfn main() -> i64 { let x: i64 = 7; let &r = x; var t = thread.spawn(|| { r }); t.join() }\n",
        "non_send_capture"
    )

    // 11. Escaping borrowed non-copy value out of Mutex.with_lock closure
    assert check_must_fail(
        gbin, "lock_escape_borrow",
        "use std.sync.{Mutex}\nfn main() -> i64 { let ms = Mutex[str].new(\"hi\"); let _ = ms.with_lock(|s| s); 0 }\n",
        "borrowed_value_escape"
    )
}
