// Native platform contract tests. The compiler resolves std.rt_os for the
// selected target. No test below depends on Unix file descriptors or syscalls.
use std.rt_os
use std.rt_common
use std.rt_str

test "runtime: mapped pages start clear and resizing preserves their prefix" {
    let page = rt_os.OS_PAGE_SIZE
    assert(page >= 4096 && (page & (page - 1)) == 0, "power-of-two page size")
    let base = rt_os.os_map(page)
    assert(base != 0 && (base & (page - 1)) == 0, "aligned map")
    assert(rt_common.rt_cstr_len(base) == 0, "fresh zero bytes")
    let n = rt_str.rt_fmt_i64_buf(-1234567890, base)
    assert(n == 11 && rt_common.rt_cstr_len(base) == n, "NUL after formatted digits")
    assert(rt_common.rt_memchr(base, 55, n) == base + 7, "unaligned byte search")
    assert(rt_common.rt_count_byte(base, n, 55) == 1, "exact SWAR match count")
    assert(rt_common.rt_memcmp(base + 1, base + 2, 8) < 0, "word compare")
    let grown = rt_os.os_remap(base, page, page * 3)
    // Returning zero is valid on OSes without a remap operation. The
    // allocator then copies and releases the original block itself.
    let data = if grown == 0 { base } else { grown }
    let size = if grown == 0 { page } else { page * 3 }
    assert(rt_str.grace_str_parse_i64_or(data, 0) == -1234567890, "original data")
    assert(rt_os.os_unmap(data, size) == 0, "mapping released")
}

test "runtime: OS entropy, guarded stack memory, wake and monotonic time" {
    let page = rt_os.OS_PAGE_SIZE
    let base = rt_os.os_map(page * 2)
    assert(base != 0 && rt_os.os_guard_page(base) == 0, "guard first page")
    let ptr = base + page
    // A nonmatching wait must return immediately, even without a wake.
    let _ = rt_os.os_futex_wait(ptr, 1)
    let _ = rt_os.os_futex_wake(ptr, 1)
    assert(rt_os.os_getrandom(ptr, 257) == 257, "full entropy request")
    assert(rt_common.rt_cstr_len(ptr + 257) == 0, "unchanged byte after entropy")
    assert(rt_os.os_unmap(base, page * 2) == 0, "guarded mapping released")
    let id = rt_os.os_thread_id()
    let start = rt_os.os_monotonic_ns()
    rt_os.os_yield()
    assert(rt_os.os_sleep_ns(1000000) == 0, "sleep")
    assert(rt_os.os_monotonic_ns() > start, "clock advanced")
    assert(id != 0 && id == rt_os.os_thread_id(), "stable thread id")
}

test "runtime: unsigned arithmetic handles either high bit" {
    assert(rt_common.rt_u64_shr(-1, 63) == 1)
    assert(rt_common.rt_u64_lt(0, -1))
    assert(rt_common.rt_u64_div(-1, 10) == 1844674407370955161)
    assert(rt_common.rt_u64_rem(-1, 10) == 5)
    assert(rt_common.rt_u64_div(-2, -1) == 0)
    assert(rt_common.rt_u64_rem(-2, -1) == -2)
}
