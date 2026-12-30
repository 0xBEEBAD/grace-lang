//! Native memory allocator, scoped arenas, startup and fatal traps.
//! Small allocations use 19 size classes and 256 KiB slabs. Larger blocks
//! use page mappings from the OS. Each block has a 16-byte header storing
//! its allocation kind and slab class or full mapping size.

use std.rt_common.*
use std.rt_os.{OS_PAGE_SIZE, os_init_args, os_set_thread_ptr, os_write_all, os_exit,
    os_map, os_unmap, os_remap, os_futex_wait, os_futex_wake}

// ===========================================================================
// 1. Runtime Startup Globals (`argc`, `argv`, `envp`) & Arena Fast-Path Cursors
// ===========================================================================

pub static mut g_rt_argc:   i64 = 0
pub static mut g_rt_argv:   i64 = 0
pub static mut g_rt_envp:   i64 = 0

// Runtime ABI shared with MIR lowering and each native startup stub.
// The first word points to this record; __cpu.thread_ptr() reads its base.
pub const RT_TLS_SIZE: i64       = 64
pub const RT_ARENA_CUR: i64      = 8
pub const RT_ARENA_END: i64      = 16
pub const RT_ERROR_FLAG: i64     = 24
pub const RT_ARENA_TOP: i64      = 32
pub const RT_SIM_NOW: i64        = 40
pub const RT_SIM_ACTIVE: i64     = 48
pub const RT_CUR_FIBER: i64      = 56

pub fn rt_tls_init(base: i64) {
    __mem.memset(base, 0, RT_TLS_SIZE)
    __mem.store_i64(base, base)
    if os_set_thread_ptr(base) != 0 {
        grace_trap(__mem.ptr_of("startup"), __mem.ptr_of("failed to initialize thread-local storage"))
    }
}

pub fn grace_rt_set_args(argc: i64, argv: i64, envp: i64) {
    g_rt_argc = argc
    g_rt_argv = argv
    g_rt_envp = envp
}

/// The startup stub reserves a record above the main thread's call frames.
pub fn grace_rt_init(argc: i64, argv: i64, envp: i64, tls: i64) {
    rt_tls_init(tls)
    os_init_args(argc, argv, envp)
}

// ===========================================================================
// 2. Zero-Allocation Fatal Trap & Assertion Failure
// ===========================================================================

/// Prints `"grace trap [kind]: msg\n"` to stderr (fd 2) via os_write_all
/// and terminates the process group with exit code 101. Never allocates memory.
pub fn grace_trap(kind_ptr: i64, msg_ptr: i64) {
    let pfx = __mem.ptr_of("grace trap [")
    let _ = os_write_all(2, pfx, 12)
    var kp: i64 = kind_ptr
    if kp == 0 { kp = __mem.ptr_of("trap") }
    let klen = rt_cstr_len(kp)
    if klen > 0 {
        let _ = os_write_all(2, kp, klen)
    }
    let mid = __mem.ptr_of("]: ")
    let _ = os_write_all(2, mid, 3)
    if msg_ptr != 0 {
        let mlen = rt_cstr_len(msg_ptr)
        if mlen > 0 {
            let _ = os_write_all(2, msg_ptr, mlen)
        }
    }
    let nl = __mem.ptr_of("\n")
    let _ = os_write_all(2, nl, 1)
    os_exit(101)
}

/// Assertion failure entry point.
pub fn grace_assert_fail(msg_ptr: i64) {
    var mp: i64 = msg_ptr
    if mp == 0 { mp = __mem.ptr_of("assertion failed") }
    grace_trap(__mem.ptr_of("assertion_failed"), mp)
}

// ===========================================================================
// 3. Segregated slabs and page mappings (19 Classes: 16B..16384B)
// ===========================================================================

const ALLOC_NUM_CLASSES: i64 = 19
const ALLOC_MAX_SMALL:   i64 = 16384
const ALLOC_HDR_SIZE:    i64 = 16
const ALLOC_SLAB_BYTES:  i64 = 262144 // 256 KiB per slab

// Block header magic tags at `[ptr - 16]`
const ALLOC_MAGIC_SLAB:  i64 = 0x4752414345534C42 // "GRACESLB"
const ALLOC_MAGIC_MMAP:  i64 = 0x47524143454D4D50 // "GRACEMMP"
const ALLOC_MAGIC_FREE:  i64 = 0x4752414345465245 // "GRACEFRE"

// Lazily mapped metadata page: 19 cache-line-aligned (64B) class descriptors.
// Class `c` descriptor at `g_alloc_meta + c * 64`:
//   [0]  lock       (3-state futex mutex: 0=free, 1=locked, 2=contended)
//   [8]  free_head  (intrusive singly-linked list of freed user pointers)
//   [16] slab_cur   (bump cursor inside active 256 KiB slab)
//   [24] slab_end   (end address of active 256 KiB slab)
//   [32] slab_count (number of 256 KiB slabs mapped for this class)
static mut g_alloc_meta: i64 = 0

// Validate layout arithmetic before changing a collection's capacity. A wrapped
// byte count must never turn a large logical capacity into a short allocation.
@inline
pub fn rt_size_add(a: i64, b: i64) -> i64 {
    if a < 0 || b < 0 || a > RT_I64_MAX - b {
        grace_trap(__mem.ptr_of("oom"), __mem.ptr_of("allocation size overflow"))
    }
    a + b
}

@inline
pub fn rt_size_mul(count: i64, stride: i64) -> i64 {
    if count < 0 || stride < 0 || (stride > 0 && count > RT_I64_MAX / stride) {
        grace_trap(__mem.ptr_of("oom"), __mem.ptr_of("allocation size overflow"))
    }
    count * stride
}

pub fn rt_grow_capacity(cap: i64, need: i64, initial: i64) -> i64 {
    var n = if cap > 0 { cap } else { initial }
    while n < need {
        if n > RT_I64_MAX / 2 { return need }
        n *= 2
    }
    n
}

/// Maps requested payload `bytes > 0` to slab size class `0..18`, or `-1` if `> 16384`.
fn rt_size_to_class(bytes: i64) -> i64 {
    if bytes <= 256 {
        if bytes <= 64 {
            if bytes <= 16 { return 0 }
            return (bytes - 1) >> 4
        }
        if bytes <= 128 {
            if bytes <= 96 { return 4 }
            return 5
        }
        if bytes <= 192 { return 6 }
        return 7
    }
    if bytes <= 2048 {
        if bytes <= 512 {
            if bytes <= 384 { return 8 }
            return 9
        }
        if bytes <= 1024 {
            if bytes <= 768 { return 10 }
            return 11
        }
        if bytes <= 1536 { return 12 }
        return 13
    }
    if bytes <= 4096 {
        if bytes <= 3072 { return 14 }
        return 15
    }
    if bytes <= 8192 {
        if bytes <= 6144 { return 16 }
        return 17
    }
    if bytes <= 16384 { return 18 }
    -1
}

/// Returns the user payload capacity in bytes for slab class `0..18`.
fn rt_class_size(cls: i64) -> i64 {
    if cls <= 7 {
        if cls == 0 { return 16 }
        if cls == 1 { return 32 }
        if cls == 2 { return 48 }
        if cls == 3 { return 64 }
        if cls == 4 { return 96 }
        if cls == 5 { return 128 }
        if cls == 6 { return 192 }
        return 256
    }
    if cls <= 13 {
        if cls == 8  { return 384 }
        if cls == 9  { return 512 }
        if cls == 10 { return 768 }
        if cls == 11 { return 1024 }
        if cls == 12 { return 1536 }
        return 2048
    }
    if cls == 14 { return 3072 }
    if cls == 15 { return 4096 }
    if cls == 16 { return 6144 }
    if cls == 17 { return 8192 }
    16384
}

fn rt_alloc_ensure_meta() -> i64 {
    let m = __atomic.load(__mem.addr_of(g_alloc_meta))
    if m != 0 { return m }
    let page = os_map(OS_PAGE_SIZE)
    if page == 0 {
        grace_trap(__mem.ptr_of("oom"), __mem.ptr_of("failed to map allocator metadata"))
    }
    if __atomic.cas(__mem.addr_of(g_alloc_meta), 0, page) != 0 {
        return page
    }
    let _ = os_unmap(page, OS_PAGE_SIZE)
    __atomic.load(__mem.addr_of(g_alloc_meta))
}

fn rt_alloc_lock(lock_ptr: i64) {
    if __atomic.cas(lock_ptr, 0, 1) != 0 { return }
    var spin: i64 = 0
    while spin < 32 {
        __atomic.pause()
        if __atomic.load(lock_ptr) == 0 && __atomic.cas(lock_ptr, 0, 1) != 0 {
            return
        }
        spin += 1
    }
    while __atomic.xchg(lock_ptr, 2) != 0 {
        let _ = os_futex_wait(lock_ptr, 2)
    }
}

fn rt_alloc_unlock(lock_ptr: i64) {
    let old = __atomic.xchg(lock_ptr, 0)
    if old == 2 {
        let _ = os_futex_wake(lock_ptr, 1)
    }
}

// 2-slot lock-protected cache for recently freed large mmap blocks (<= 32 MiB + 4 KiB).
// Avoids repeated mmap/munmap + kernel page-fault overhead on large-buffer churn
// (e.g. Vec/Bytes loops). Never reused for `grace_calloc`, which flushes the cache
// so demand-zeroed allocations never inflate Peak RSS or return dirty pages.
const LARGE_CACHE_MAX: i64 = 33558528 // 32 MiB + 4 KiB

static mut g_large_rec_lock: i64 = 0
static mut g_large_rec_p0: i64   = 0
static mut g_large_rec_s0: i64   = 0
static mut g_large_rec_p1: i64   = 0
static mut g_large_rec_s1: i64   = 0

fn rt_large_cache_take(map_size: i64) -> i64 {
    if map_size > LARGE_CACHE_MAX { return 0 }
    if __atomic.xchg(__mem.addr_of(g_large_rec_lock), 1) != 0 { return 0 }
    let max_ok = map_size + (map_size >> 2)
    var hit: i64 = 0
    if g_large_rec_p0 != 0 && g_large_rec_s0 >= map_size && g_large_rec_s0 <= max_ok {
        hit = g_large_rec_p0
        g_large_rec_p0 = 0
        g_large_rec_s0 = 0
    } else if g_large_rec_p1 != 0 && g_large_rec_s1 >= map_size && g_large_rec_s1 <= max_ok {
        hit = g_large_rec_p1
        g_large_rec_p1 = 0
        g_large_rec_s1 = 0
    }
    __atomic.store(__mem.addr_of(g_large_rec_lock), 0)
    hit
}

fn rt_large_cache_put(base: i64, map_size: i64) -> bool {
    if map_size > LARGE_CACHE_MAX { return false }
    if __atomic.xchg(__mem.addr_of(g_large_rec_lock), 1) != 0 { return false }
    var evict_p: i64 = 0
    var evict_s: i64 = 0
    if g_large_rec_p0 == 0 {
        g_large_rec_p0 = base
        g_large_rec_s0 = map_size
    } else if g_large_rec_p1 == 0 {
        g_large_rec_p1 = base
        g_large_rec_s1 = map_size
    } else {
        evict_p = g_large_rec_p1
        evict_s = g_large_rec_s1
        g_large_rec_p1 = base
        g_large_rec_s1 = map_size
    }
    __atomic.store(__mem.addr_of(g_large_rec_lock), 0)
    if evict_p != 0 {
        let _ = os_unmap(evict_p, evict_s)
    }
    true
}

fn rt_large_cache_flush() {
    if __atomic.load(__mem.addr_of(g_large_rec_p0)) == 0 &&
       __atomic.load(__mem.addr_of(g_large_rec_p1)) == 0
    {
        return
    }
    if __atomic.xchg(__mem.addr_of(g_large_rec_lock), 1) != 0 { return }
    let p0 = g_large_rec_p0
    let s0 = g_large_rec_s0
    let p1 = g_large_rec_p1
    let s1 = g_large_rec_s1
    g_large_rec_p0 = 0
    g_large_rec_s0 = 0
    g_large_rec_p1 = 0
    g_large_rec_s1 = 0
    __atomic.store(__mem.addr_of(g_large_rec_lock), 0)
    if p0 != 0 { let _ = os_unmap(p0, s0) }
    if p1 != 0 { let _ = os_unmap(p1, s1) }
}

fn rt_alloc_large(bytes: i64, need_zero: bool) -> i64 {
    if bytes > RT_I64_MAX - ALLOC_HDR_SIZE - OS_PAGE_SIZE {
        grace_trap(__mem.ptr_of("oom"), __mem.ptr_of("allocation size overflow"))
    }
    let raw = bytes + ALLOC_HDR_SIZE
    let map_size = (raw + OS_PAGE_SIZE - 1) & (~(OS_PAGE_SIZE - 1))
    if !need_zero {
        let hit = rt_large_cache_take(map_size)
        if hit != 0 {
            __mem.store_i64(hit, 0, ALLOC_MAGIC_MMAP)
            return hit + ALLOC_HDR_SIZE
        }
    } else {
        rt_large_cache_flush()
    }
    let base = os_map(map_size)
    if base == 0 {
        grace_trap(__mem.ptr_of("oom"), __mem.ptr_of("failed to allocate memory"))
    }
    __mem.store_i64(base, 0, ALLOC_MAGIC_MMAP)
    __mem.store_i64(base, 8, map_size)
    base + ALLOC_HDR_SIZE
}

/// Allocates at least `bytes` bytes of 16-byte aligned memory. Traps on OOM.
pub fn grace_alloc(bytes: i64) -> i64 {
    var sz: i64 = bytes
    if sz <= 0 { sz = 1 }
    if sz > ALLOC_MAX_SMALL {
        return rt_alloc_large(sz, false)
    }
    let cls = rt_size_to_class(sz)
    let meta = rt_alloc_ensure_meta()
    let desc = meta + (cls << 6)
    rt_alloc_lock(desc)

    // 1. O(1) pop from per-class intrusive free-list
    let head = __mem.load_i64(desc, 8)
    if head != 0 {
        let nxt = __mem.load_i64(head, 0)
        __mem.store_i64(desc, 8, nxt)
        __mem.store_i64(head, -16, ALLOC_MAGIC_SLAB)
        __mem.store_i64(head, -8, cls)
        rt_alloc_unlock(desc)
        return head
    }

    // 2. O(1) bump from current 256 KiB slab
    let stride = rt_class_size(cls) + ALLOC_HDR_SIZE
    var cur: i64 = __mem.load_i64(desc, 16)
    var end: i64 = __mem.load_i64(desc, 24)
    if cur == 0 || cur + stride > end {
        let slab = os_map(ALLOC_SLAB_BYTES)
        if slab == 0 {
            rt_alloc_unlock(desc)
            grace_trap(__mem.ptr_of("oom"), __mem.ptr_of("failed to map allocator slab"))
        }
        cur = slab
        end = slab + ALLOC_SLAB_BYTES
        __mem.store_i64(desc, 24, end)
        __mem.store_i64(desc, 32, __mem.load_i64(desc, 32) + 1)
    }
    __mem.store_i64(desc, 16, cur + stride)
    __mem.store_i64(cur, 0, ALLOC_MAGIC_SLAB)
    __mem.store_i64(cur, 8, cls)
    rt_alloc_unlock(desc)
    cur + ALLOC_HDR_SIZE
}

/// Allocates zero-initialized memory for `count * size` bytes.
/// Large allocations (`> 16 KiB`) use demand-zeroed pages directly.
pub fn grace_calloc(count: i64, size: i64) -> i64 {
    if count <= 0 || size <= 0 {
        let p = grace_alloc(1)
        __mem.store_u8(p, 0, 0)
        return p
    }
    let total = rt_size_mul(count, size)
    if total > ALLOC_MAX_SMALL {
        // os_map always returns zero-initialized storage.
        return rt_alloc_large(total, true)
    }
    let p = grace_alloc(total)
    __mem.memset(p, 0, total)
    p
}

/// Releases a block previously returned by `grace_alloc`, `grace_calloc`, or `grace_realloc`.
pub fn grace_free(ptr: i64) {
    if ptr == 0 { return }
    let magic = __mem.load_i64(ptr, -16)
    let tag = __mem.load_i64(ptr, -8)
    if magic == ALLOC_MAGIC_SLAB && tag >= 0 && tag < ALLOC_NUM_CLASSES {
        let meta = rt_alloc_ensure_meta()
        let desc = meta + (tag << 6)
        rt_alloc_lock(desc)
        __mem.store_i64(ptr, -16, ALLOC_MAGIC_FREE)
        let head = __mem.load_i64(desc, 8)
        __mem.store_i64(ptr, 0, head)
        __mem.store_i64(desc, 8, ptr)
        rt_alloc_unlock(desc)
        return
    }
    if magic == ALLOC_MAGIC_MMAP && tag >= OS_PAGE_SIZE {
        __mem.store_i64(ptr, -16, ALLOC_MAGIC_FREE)
        let base = ptr - ALLOC_HDR_SIZE
        if !rt_large_cache_put(base, tag) {
            let _ = os_unmap(base, tag)
        }
        return
    }
    grace_trap(__mem.ptr_of("alloc"), __mem.ptr_of("invalid pointer or double free in grace_free"))
}

/// Resizes an existing allocation to `new_bytes`, preserving `min(old_cap, new_bytes)` bytes.
/// Uses O(1) in-place retention for same-class resizes and `os_remap` for large blocks.
pub fn grace_realloc(ptr: i64, new_bytes: i64) -> i64 {
    if ptr == 0 {
        return grace_alloc(new_bytes)
    }
    if new_bytes <= 0 {
        grace_free(ptr)
        return 0
    }
    let magic = __mem.load_i64(ptr, -16)
    let tag = __mem.load_i64(ptr, -8)
    var old_cap: i64 = 0

    if magic == ALLOC_MAGIC_SLAB && tag >= 0 && tag < ALLOC_NUM_CLASSES {
        old_cap = rt_class_size(tag)
        if new_bytes <= old_cap {
            if tag == 0 || new_bytes > rt_class_size(tag - 1) {
                return ptr
            }
        }
    } else if magic == ALLOC_MAGIC_MMAP && tag >= OS_PAGE_SIZE {
        old_cap = tag - ALLOC_HDR_SIZE
        if new_bytes <= old_cap && new_bytes > ALLOC_MAX_SMALL && new_bytes >= (old_cap >> 1) {
            return ptr
        }
        if new_bytes > ALLOC_MAX_SMALL {
            if new_bytes > RT_I64_MAX - ALLOC_HDR_SIZE - OS_PAGE_SIZE {
                grace_trap(__mem.ptr_of("oom"), __mem.ptr_of("realloc size overflow"))
            }
            let new_raw = new_bytes + ALLOC_HDR_SIZE
            let new_map_size = (new_raw + OS_PAGE_SIZE - 1) & (~(OS_PAGE_SIZE - 1))
            if new_map_size == tag {
                return ptr
            }
            let remapped = os_remap(ptr - ALLOC_HDR_SIZE, tag, new_map_size)
            if remapped != 0 {
                __mem.store_i64(remapped, 0, ALLOC_MAGIC_MMAP)
                __mem.store_i64(remapped, 8, new_map_size)
                return remapped + ALLOC_HDR_SIZE
            }
        }
    } else {
        grace_trap(__mem.ptr_of("alloc"), __mem.ptr_of("invalid pointer in grace_realloc"))
    }

    let np = grace_alloc(new_bytes)
    var copy_len: i64 = old_cap
    if new_bytes < copy_len { copy_len = new_bytes }
    if copy_len > 0 {
        __mem.memcpy(np, ptr, copy_len)
    }
    grace_free(ptr)
    np
}

// ===========================================================================
// 4. Chained-slab bump arenas
// ===========================================================================
//
//   GraceArenaSlab (24B): [0]=next, [8]=buf, [16]=cap
//   GraceArena (56B): [0]=parent, [8]=slabs, [16]=saved_cur, [24]=saved_end,
//                     [32]=next_slab_cap, [40]=own_cur, [48]=own_end

const ARENA_SLAB_SZ:      i64 = 24
const ARENA_HDR_SZ:       i64 = 56
const ARENA_INIT_CAP:     i64 = 4096
const ARENA_MAX_SLAB_CAP: i64 = 4194304 // 4 MiB

/// Allocates a fresh chained-slab bump arena.
pub fn grace_arena_new() -> i64 {
    let a = grace_calloc(1, ARENA_HDR_SZ)
    __mem.store_i64(a, 32, ARENA_INIT_CAP)
    a
}

// Tiny lock-protected recycling cache for large arena slabs (32 KiB .. 4 MiB)
// so scoped bump arenas (`arena { ... }`) avoid repeated mmap/munmap page faults.
static mut g_arena_rec_lock: i64 = 0
static mut g_arena_rec_p0: i64   = 0
static mut g_arena_rec_c0: i64   = 0
static mut g_arena_rec_p1: i64   = 0
static mut g_arena_rec_c1: i64   = 0
static mut g_arena_rec_p2: i64   = 0
static mut g_arena_rec_c2: i64   = 0
static mut g_arena_rec_p3: i64   = 0
static mut g_arena_rec_c3: i64   = 0

fn rt_arena_take_slab(cap: i64) -> i64 {
    if cap <= ALLOC_MAX_SMALL || cap > ARENA_MAX_SLAB_CAP { return 0 }
    if __atomic.xchg(__mem.addr_of(g_arena_rec_lock), 1) != 0 { return 0 }
    var hit: i64 = 0
    if g_arena_rec_p0 != 0 && g_arena_rec_c0 == cap {
        hit = g_arena_rec_p0; g_arena_rec_p0 = 0; g_arena_rec_c0 = 0
    } else if g_arena_rec_p1 != 0 && g_arena_rec_c1 == cap {
        hit = g_arena_rec_p1; g_arena_rec_p1 = 0; g_arena_rec_c1 = 0
    } else if g_arena_rec_p2 != 0 && g_arena_rec_c2 == cap {
        hit = g_arena_rec_p2; g_arena_rec_p2 = 0; g_arena_rec_c2 = 0
    } else if g_arena_rec_p3 != 0 && g_arena_rec_c3 == cap {
        hit = g_arena_rec_p3; g_arena_rec_p3 = 0; g_arena_rec_c3 = 0
    }
    __atomic.store(__mem.addr_of(g_arena_rec_lock), 0)
    hit
}

fn rt_arena_put_slab(buf: i64, cap: i64) {
    if buf == 0 { return }
    if cap > ALLOC_MAX_SMALL && cap <= ARENA_MAX_SLAB_CAP &&
        __atomic.xchg(__mem.addr_of(g_arena_rec_lock), 1) == 0
    {
        var evict: i64 = 0
        if g_arena_rec_p0 == 0 {
            g_arena_rec_p0 = buf; g_arena_rec_c0 = cap
        } else if g_arena_rec_p1 == 0 {
            g_arena_rec_p1 = buf; g_arena_rec_c1 = cap
        } else if g_arena_rec_p2 == 0 {
            g_arena_rec_p2 = buf; g_arena_rec_c2 = cap
        } else if g_arena_rec_p3 == 0 {
            g_arena_rec_p3 = buf; g_arena_rec_c3 = cap
        } else {
            evict = g_arena_rec_p3
            g_arena_rec_p3 = buf; g_arena_rec_c3 = cap
        }
        __atomic.store(__mem.addr_of(g_arena_rec_lock), 0)
        if evict != 0 { grace_free(evict) }
        return
    }
    grace_free(buf)
}

fn rt_arena_add_slab(tls: i64, a: i64, min_bytes: i64) {
    var cap: i64 = __mem.load_i64(a, 32)
    if cap < min_bytes { cap = min_bytes }
    let s = grace_alloc(ARENA_SLAB_SZ)
    var buf = rt_arena_take_slab(cap)
    if buf == 0 { buf = grace_alloc(cap) }
    __mem.store_i64(s, 0, __mem.load_i64(a, 8))
    __mem.store_i64(s, 8, buf)
    __mem.store_i64(s, 16, cap)
    __mem.store_i64(a, 8, s)
    if a == __mem.load_i64(tls, RT_ARENA_TOP) {
        __mem.store_i64(tls, RT_ARENA_CUR, buf)
        __mem.store_i64(tls, RT_ARENA_END, buf + cap)
    } else {
        __mem.store_i64(a, 40, buf)
        __mem.store_i64(a, 48, buf + cap)
    }
    let next_cap = __mem.load_i64(a, 32)
    if next_cap < ARENA_MAX_SLAB_CAP {
        __mem.store_i64(a, 32, next_cap * 2)
    }
}

/// Pushes a scope on the calling thread's arena stack.
pub fn grace_arena_push() {
    let tls = __cpu.thread_ptr()
    let a = grace_arena_new()
    __mem.store_i64(a, 0, __mem.load_i64(tls, RT_ARENA_TOP))
    __mem.store_i64(a, 16, __mem.load_i64(tls, RT_ARENA_CUR))
    __mem.store_i64(a, 24, __mem.load_i64(tls, RT_ARENA_END))
    __mem.store_i64(tls, RT_ARENA_TOP, a)
    __mem.store_i64(tls, RT_ARENA_CUR, 0)
    __mem.store_i64(tls, RT_ARENA_END, 0)
}

/// Frees an arena and every slab linked to it.
pub fn grace_arena_free(a: i64) {
    if a == 0 { return }
    var s: i64 = __mem.load_i64(a, 8)
    while s != 0 {
        let nxt = __mem.load_i64(s, 0)
        let buf = __mem.load_i64(s, 8)
        let cap = __mem.load_i64(s, 16)
        if buf != 0 { rt_arena_put_slab(buf, cap) }
        grace_free(s)
        s = nxt
    }
    grace_free(a)
}

/// Pops the active scope arena, restoring the enclosing arena's cursors and freeing all slabs.
pub fn grace_arena_pop() {
    let tls = __cpu.thread_ptr()
    let a = __mem.load_i64(tls, RT_ARENA_TOP)
    if a == 0 { return }
    __mem.store_i64(tls, RT_ARENA_TOP, __mem.load_i64(a, 0))
    __mem.store_i64(tls, RT_ARENA_CUR, __mem.load_i64(a, 16))
    __mem.store_i64(tls, RT_ARENA_END, __mem.load_i64(a, 24))
    grace_arena_free(a)
}

fn rt_arena_alloc(tls: i64, a: i64, bytes: i64) -> i64 {
    var sz: i64 = bytes
    if sz <= 0 { sz = 8 }
    let aligned = rt_size_add(sz, 7) & (~7)
    if a == 0 { return grace_alloc(aligned) }
    if a == __mem.load_i64(tls, RT_ARENA_TOP) {
        var cur = __mem.load_i64(tls, RT_ARENA_CUR)
        if aligned > __mem.load_i64(tls, RT_ARENA_END) - cur {
            rt_arena_add_slab(tls, a, aligned)
            cur = __mem.load_i64(tls, RT_ARENA_CUR)
        }
        __mem.store_i64(tls, RT_ARENA_CUR, cur + aligned)
        return cur
    }
    // Standalone Arena.alloc must not change the compiler's scoped bump cursor.
    var cur = __mem.load_i64(a, 40)
    if aligned > __mem.load_i64(a, 48) - cur {
        rt_arena_add_slab(tls, a, aligned)
        cur = __mem.load_i64(a, 40)
    }
    __mem.store_i64(a, 40, cur + aligned)
    cur
}

/// Allocates an 8-byte aligned block in arena `a`.
pub fn grace_arena_alloc(a: i64, bytes: i64) -> i64 {
    rt_arena_alloc(__cpu.thread_ptr(), a, bytes)
}

/// Slow path for the compiler's inline bump pointer allocation.
pub fn grace_alloc_struct_slow(bytes: i64) -> i64 {
    let tls = __cpu.thread_ptr()
    rt_arena_alloc(tls, __mem.load_i64(tls, RT_ARENA_TOP), bytes)
}
