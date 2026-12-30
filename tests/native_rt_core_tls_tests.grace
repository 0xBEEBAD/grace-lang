// Run with --backend native. In addition to language-level concurrency,
// cover storage owned by the native allocator and startup code.

use std.thread
use std.sync_ext.{Barrier}
use std.rt_alloc
use std.rt_str

struct Marker {
    value: i64,
}

fn scoped_branch(delay: i64, value: i64) -> i64 with task.Async + Clock {
    with Arena.new() {
        let marker = Marker { value: value }
        task.sleep(delay)
        marker.value
    }
}

fn scoped_race() -> i64 with task.Async + Clock {
    task.race(
        { scoped_branch(7.ms, 1) },
        { scoped_branch(2.ms, 2) },
    )
}

test "runtime: a losing fiber can be suspended inside its own arena" {
    with task.deterministic(seed: 0) {
        with Arena.new() {
            let caller = Marker { value: 17 }
            for i in 0..16 {
                assert(scoped_race() == 2, "winning fiber")
                assert(caller.value == 17, "caller arena remains active")
            }
            assert(Clock.now() == 32.ms, "fiber wake times")
        }
    }
}

test "runtime: main and worker threads have independent arena stacks and clocks" {
    let gate = Barrier.new(2)
    with task.deterministic(seed: 0) {
        task.sleep(31.ms)
        var child = thread.spawn(|| {
            with task.deterministic(seed: 1) {
                with Arena.new() {
                    let marker = Marker { value: 12 }
                    task.sleep(11.ms)
                    let _ = gate.wait()
                    let _ = gate.wait()
                    assert(marker.value == 12 && Clock.now() == 11.ms, "child state")
                }
            }
            1
        })
        assert(child.is_valid(), "spawn")
        with Arena.new() {
            let marker = Marker { value: 13 }
            let _ = gate.wait()
            assert(Clock.now() == 31.ms, "main clock unchanged")
            task.sleep(1.ms)
            let _ = gate.wait()
            assert(child.join() == 1, "join")
            assert(marker.value == 13 && Clock.now() == 32.ms, "main state")
        }
    }
}

test "runtime: manual arenas never borrow or redirect the scoped bump cursor" {
    let a = rt_alloc.grace_arena_new()
    let first = rt_alloc.grace_arena_alloc(a, 13)
    with Arena.new() {
        let before = Marker { value: 42 }
        let second = rt_alloc.grace_arena_alloc(a, 16)
        assert(second == first + 16, "manual cursor, eight-byte alignment")
        rt_alloc.grace_arena_free(a)
        let after = Marker { value: 43 }
        assert(before.value == 42 && after.value == 43, "scoped allocations survived manual free")
    }
}

test "runtime: realloc preserves the prefix when moving between slabs and pages" {
    let a = rt_alloc.grace_calloc(32, 1)
    assert((a & 15) == 0, "slab alignment")
    let _ = rt_str.rt_fmt_i64_buf(-1234567890123456, a)
    let b = rt_alloc.grace_realloc(a, 20000)
    let c = rt_alloc.grace_realloc(b, 1048576)
    assert((c & 15) == 0, "mapped allocation alignment")
    let d = rt_alloc.grace_realloc(c, 24)
    assert(rt_str.grace_str_parse_i64_or(d, 0) == -1234567890123456, "data after shrink")
    rt_alloc.grace_free(d)
}
