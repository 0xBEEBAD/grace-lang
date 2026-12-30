// Cross-build with --backend native --target windows-x64 and run the PE on Windows.
use std.rt_os.*
use std.rt_alloc
use std.rt_str
use std.thread
use std.sys
use std.str

fn check_utf16() {
    // U+1F30E occupies four UTF-8 bytes and two UTF-16 code units.
    let sb = rt_str.grace_sb_new()
    rt_str.grace_sb_push_byte(sb, 0xF0)
    rt_str.grace_sb_push_byte(sb, 0x9F)
    rt_str.grace_sb_push_byte(sb, 0x8C)
    rt_str.grace_sb_push_byte(sb, 0x8E)
    let original = rt_str.grace_sb_finish(sb)
    rt_str.grace_sb_free(sb)
    let wide = win_utf8_to_utf16(original)
    assert wide != 0 && win_wcslen(wide) == 2
    let back = win_utf16_to_utf8(wide)
    assert back != 0 && rt_str.grace_str_eq(back, original) == 1
    rt_alloc.grace_free(original)
    rt_alloc.grace_free(wide)
    rt_alloc.grace_free(back)

    let invalid = rt_str.grace_str_from_byte(0xFF)
    assert win_utf8_to_utf16(invalid) == 0
    rt_alloc.grace_free(invalid)
}

fn check_worker() -> i64 with task.Async + Clock {
    task.race({ task.sleep(3.ms); 1 }, { task.sleep(1.ms); 2 })
}

fn main() -> i64 {
    assert sys.argc() > 0 && str.len(sys.arg(0)) > 0
    assert rt_alloc.g_rt_argv != 0 && rt_alloc.g_rt_envp != 0
    assert win_u32(-1) == 4294967295
    assert win_i32(0x1234567880000000) == -2147483648
    assert win_i32(0x12345678FFFFFFFF) == -1
    check_utf16()

    let base = os_map(2 * OS_PAGE_SIZE)
    assert base != 0 && os_guard_page(base) == 0
    let data = base + OS_PAGE_SIZE
    // The newly committed word is zero, so this wait must return immediately.
    assert os_futex_wait(data, 1) == 0
    assert os_getrandom(data, 64) == 64
    assert os_unmap(base, 2 * OS_PAGE_SIZE) == 0

    let start = os_monotonic_ns()
    with task.deterministic(seed: 0) {
        task.sleep(17.ms)
        var worker = thread.spawn(|| {
            with task.deterministic(seed: 1) {
                assert check_worker() == 2
                assert Clock.now() == 1.ms
            }
            thread.current_id()
        })
        assert worker.is_valid()
        let tid = worker.join()
        assert tid > 0 && tid != thread.current_id()
        assert Clock.now() == 17.ms
    }
    thread.sleep_ns(1_000_000)
    assert start > 0 && os_monotonic_ns() > start
    println("Win64 runtime checks passed")
    0
}
