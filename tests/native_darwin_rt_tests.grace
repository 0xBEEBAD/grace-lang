// Run with the native macos-arm64 backend. The same checks can exercise the
// shared runtime contract on other native targets.
use std.rt_os.*
use std.rt_common.{rt_memcmp}
use std.thread

test "a guarded mapping leaves the next page writable" {
    let size = OS_PAGE_SIZE * 2
    let p = os_map(size)
    assert p != 0 && (p & (OS_PAGE_SIZE - 1)) == 0
    assert rt_memcmp(p, p + OS_PAGE_SIZE, OS_PAGE_SIZE) == 0
    assert os_guard_page(p) == 0
    assert os_getrandom(p + OS_PAGE_SIZE, OS_PAGE_SIZE) == OS_PAGE_SIZE
    assert os_unmap(p, size) == 0
}

test "the monotonic clock advances across a native sleep" {
    let start = os_monotonic_ns()
    assert os_sleep_ns(1.ms) == 0
    os_yield()
    assert os_monotonic_ns() > start
}

fn worker_race() -> i64 with task.Async + Clock {
    task.race({ task.sleep(4.ms); 11 }, { task.sleep(1.ms); 22 })
}

test "new fibers inherit the worker's thread-local clock" {
    with task.deterministic(seed: 0) {
        task.sleep(9.ms)
        var worker = thread.spawn(|| {
            with task.deterministic(seed: 1) {
                task.sleep(2.ms)
                assert worker_race() == 22
                assert Clock.now() == 3.ms
            }
            thread.current_id()
        })
        assert worker.is_valid()
        let tid = worker.join()
        assert tid > 0 && tid != thread.current_id()
        assert Clock.now() == 9.ms
    }
}
