//! Grace 100% Pure-Grace Sorting, Selection & Binary Search (`std.sort`).
//!
//! Zero C runtime (`__rt.sort_*`) dependencies:
//! - `asc` / `desc`: Hybrid 8-bit/11-bit LSD Radix Sort (`n >= 2048`, O(N) linear time
//!   with constant-slice skipping & sorted/reversed fast paths) + Pattern-Defeating
//!   Quicksort (`pdqsort`) with median-of-3 / Tukey ninther pivots, insertion sort
//!   cutoff (`<= 24`), partial insertion sort, equal-element partitioning, and heapsort
//!   worst-case O(N log N) guarantee.
//! - `nth_element`: O(N) expected Quickselect with median-of-3 / ninther & heapsort guard.
//! - `sort_f64_asc` / `sort_f64_desc`: Exact IEEE-754 totalOrder sort
//!   (`-NaN < -Inf < -finite < -0.0 < +0.0 < +finite < +Inf < +NaN`), O(N) radix for large `n`.
//! - `sort_str_asc` / `sort_str_desc`: Zero-allocation 3-way PDQSort over contiguous byte arena
//!   with 8-byte SWAR big-endian comparisons.
//! - `sort_by`: Generic comparator PDQSort with heapsort fallback.
//! - `is_sorted`, `binary_search`, `lower_bound`, `upper_bound`.

use std.bits
use std.math
use std.str
use std.simd.{u8x32}

const PDQ_INSERTION_THRESHOLD: i64 = 24
const PDQ_NINTHER_THRESHOLD: i64   = 128
const RADIX_THRESHOLD: i64         = 2048
const RADIX11_THRESHOLD: i64       = 8192
const SIGN_BIT: i64                = 1 << 63
const DESC_MASK: i64               = 0x7FFFFFFFFFFFFFFF

// ===========================================================================
// 1. Helpers
// ===========================================================================

@inline
fn log2_floor(n: i64) -> i64 {
    if n <= 1 { return 0 }
    63 - bits.clz(n)
}

@inline
fn swap_i64(mut v: Vec[i64], i: i64, j: i64) {
    let t = v[i]
    v[i] = v[j]
    v[j] = t
}

@inline
fn reverse_i64(mut v: Vec[i64]) {
    var lo: i64 = 0
    var hi: i64 = v.len() - 1
    while lo < hi {
        let t = v[lo]
        v[lo] = v[hi]
        v[hi] = t
        lo += 1
        hi -= 1
    }
}

@inline
fn sort2_i64(mut v: Vec[i64], a: i64, b: i64, desc_mode: bool) {
    let va = v[a]
    let vb = v[b]
    let need_swap = if desc_mode { vb > va } else { vb < va }
    if need_swap {
        v[a] = vb
        v[b] = va
    }
}

@inline
fn sort3_i64(mut v: Vec[i64], a: i64, b: i64, c: i64, desc_mode: bool) {
    sort2_i64(mut v, a, b, desc_mode)
    sort2_i64(mut v, b, c, desc_mode)
    sort2_i64(mut v, a, b, desc_mode)
}

@inline
fn lt_i64(a: i64, b: i64, desc_mode: bool) -> bool {
    if desc_mode { a > b } else { a < b }
}

// ===========================================================================
// 2. Pattern-Defeating Quicksort (PDQSort) for `Vec[i64]`
// ===========================================================================

fn pdq_insertion_sort_i64(mut v: Vec[i64], begin: i64, end: i64, desc_mode: bool) {
    if end - begin <= 1 { return }
    var cur = begin + 1
    while cur < end {
        let val = v[cur]
        var sift = cur
        if lt_i64(val, v[begin], desc_mode) {
            while sift > begin {
                v[sift] = v[sift - 1]
                sift -= 1
            }
            v[begin] = val
        } else {
            while sift > begin && lt_i64(val, v[sift - 1], desc_mode) {
                v[sift] = v[sift - 1]
                sift -= 1
            }
            v[sift] = val
        }
        cur += 1
    }
}

fn pdq_partial_insertion_sort_i64(mut v: Vec[i64], begin: i64, end: i64, desc_mode: bool) -> bool {
    if end - begin <= 1 { return true }
    var limit: i64 = 0
    var cur = begin + 1
    while cur < end {
        let val = v[cur]
        if lt_i64(val, v[cur - 1], desc_mode) {
            var sift = cur
            while sift > begin && lt_i64(val, v[sift - 1], desc_mode) {
                v[sift] = v[sift - 1]
                sift -= 1
            }
            v[sift] = val
            limit += cur - sift
            if limit > 8 { return false }
        }
        cur += 1
    }
    true
}

fn pdq_heapsort_i64(mut v: Vec[i64], begin: i64, end: i64, desc_mode: bool) {
    let n = end - begin
    if n <= 1 { return }
    var i = (n >> 1) - 1
    while i >= 0 {
        var cur = i
        let val = v[begin + cur]
        while true {
            var c = (cur << 1) + 1
            if c >= n { break }
            if c + 1 < n && lt_i64(v[begin + c], v[begin + c + 1], desc_mode) {
                c += 1
            }
            if !lt_i64(val, v[begin + c], desc_mode) { break }
            v[begin + cur] = v[begin + c]
            cur = c
        }
        v[begin + cur] = val
        i -= 1
    }
    var heap_end = n - 1
    while heap_end > 0 {
        let val = v[begin + heap_end]
        v[begin + heap_end] = v[begin]
        var cur: i64 = 0
        while true {
            var c = (cur << 1) + 1
            if c >= heap_end { break }
            if c + 1 < heap_end && lt_i64(v[begin + c], v[begin + c + 1], desc_mode) {
                c += 1
            }
            if !lt_i64(val, v[begin + c], desc_mode) { break }
            v[begin + cur] = v[begin + c]
            cur = c
        }
        v[begin + cur] = val
        heap_end -= 1
    }
}

/// Partitions `v[begin..end)` around `v[begin]`.
/// Returns `(pivot_pos << 1) | already_partitioned`.
fn pdq_partition_right_i64(mut v: Vec[i64], begin: i64, end: i64, desc_mode: bool) -> i64 {
    let pivot = v[begin]
    var first = begin + 1
    var last = end
    while first < last && lt_i64(v[first], pivot, desc_mode) {
        first += 1
    }
    while first < last && !lt_i64(v[last - 1], pivot, desc_mode) {
        last -= 1
    }
    let already_part = first >= last
    if !already_part {
        swap_i64(mut v, first, last - 1)
        first += 1
        last -= 1
        while true {
            while first < last && lt_i64(v[first], pivot, desc_mode) {
                first += 1
            }
            while first < last && !lt_i64(v[last - 1], pivot, desc_mode) {
                last -= 1
            }
            if first >= last { break }
            swap_i64(mut v, first, last - 1)
            first += 1
            last -= 1
        }
    }
    let pivot_pos = first - 1
    v[begin] = v[pivot_pos]
    v[pivot_pos] = pivot
    (pivot_pos << 1) | (if already_part { 1 } else { 0 })
}

/// Groups all elements `<= pivot` on the left when `pivot == v[begin - 1]`.
fn pdq_partition_left_i64(mut v: Vec[i64], begin: i64, end: i64, desc_mode: bool) -> i64 {
    let pivot = v[begin]
    var first = begin + 1
    var last = end
    while first < last && lt_i64(pivot, v[last - 1], desc_mode) {
        last -= 1
    }
    while first < last && !lt_i64(pivot, v[first], desc_mode) {
        first += 1
    }
    while first < last {
        swap_i64(mut v, first, last - 1)
        first += 1
        last -= 1
        while first < last && lt_i64(pivot, v[last - 1], desc_mode) {
            last -= 1
        }
        while first < last && !lt_i64(pivot, v[first], desc_mode) {
            first += 1
        }
    }
    let pivot_pos = first - 1
    v[begin] = v[pivot_pos]
    v[pivot_pos] = pivot
    pivot_pos
}

fn pdq_loop_i64(mut v: Vec[i64], begin0: i64, end0: i64, bad0: i64, leftmost0: bool, desc_mode: bool) {
    var begin = begin0
    var end = end0
    var bad_allowed = bad0
    var leftmost = leftmost0
    while true {
        let size = end - begin
        if size <= PDQ_INSERTION_THRESHOLD {
            pdq_insertion_sort_i64(mut v, begin, end, desc_mode)
            return
        }
        let s2 = size >> 1
        if size > PDQ_NINTHER_THRESHOLD {
            sort3_i64(mut v, begin, begin + s2, end - 1, desc_mode)
            sort3_i64(mut v, begin + 1, begin + (s2 - 1), end - 2, desc_mode)
            sort3_i64(mut v, begin + 2, begin + (s2 + 1), end - 3, desc_mode)
            sort3_i64(mut v, begin + (s2 - 1), begin + s2, begin + (s2 + 1), desc_mode)
            swap_i64(mut v, begin, begin + s2)
        } else {
            sort3_i64(mut v, begin + s2, begin, end - 1, desc_mode)
        }
        if !leftmost && !lt_i64(v[begin - 1], v[begin], desc_mode) {
            begin = pdq_partition_left_i64(mut v, begin, end, desc_mode) + 1
            continue
        }
        let packed = pdq_partition_right_i64(mut v, begin, end, desc_mode)
        let pivot_pos = packed >> 1
        let already_part = (packed & 1) != 0
        let l_size = pivot_pos - begin
        let r_size = end - (pivot_pos + 1)
        let highly_unbalanced = (l_size < (size >> 3)) || (r_size < (size >> 3))
        if highly_unbalanced {
            bad_allowed -= 1
            if bad_allowed <= 0 {
                pdq_heapsort_i64(mut v, begin, end, desc_mode)
                return
            }
            if l_size >= PDQ_INSERTION_THRESHOLD {
                swap_i64(mut v, begin, begin + (l_size >> 2))
                swap_i64(mut v, pivot_pos - 1, pivot_pos - (l_size >> 2))
                if l_size > PDQ_NINTHER_THRESHOLD {
                    swap_i64(mut v, begin + 1, begin + (l_size >> 2) + 1)
                    swap_i64(mut v, begin + 2, begin + (l_size >> 2) + 2)
                    swap_i64(mut v, pivot_pos - 2, pivot_pos - (l_size >> 2) - 1)
                    swap_i64(mut v, pivot_pos - 3, pivot_pos - (l_size >> 2) - 2)
                }
            }
            if r_size >= PDQ_INSERTION_THRESHOLD {
                swap_i64(mut v, pivot_pos + 1, pivot_pos + 1 + (r_size >> 2))
                swap_i64(mut v, end - 1, end - (r_size >> 2))
                if r_size > PDQ_NINTHER_THRESHOLD {
                    swap_i64(mut v, pivot_pos + 2, pivot_pos + 2 + (r_size >> 2))
                    swap_i64(mut v, pivot_pos + 3, pivot_pos + 3 + (r_size >> 2))
                    swap_i64(mut v, end - 2, end - (r_size >> 2) - 1)
                    swap_i64(mut v, end - 3, end - (r_size >> 2) - 2)
                }
            }
        } else if already_part {
            if pdq_partial_insertion_sort_i64(mut v, begin, pivot_pos, desc_mode) &&
                pdq_partial_insertion_sort_i64(mut v, pivot_pos + 1, end, desc_mode)
            {
                return
            }
        }
        // Recurse on smaller side, loop on larger side -> guaranteed O(log N) stack depth
        if l_size < r_size {
            pdq_loop_i64(mut v, begin, pivot_pos, bad_allowed, leftmost, desc_mode)
            begin = pivot_pos + 1
            leftmost = false
        } else {
            pdq_loop_i64(mut v, pivot_pos + 1, end, bad_allowed, false, desc_mode)
            end = pivot_pos
        }
    }
}

// ===========================================================================
// 3. In-Place IPS4o Block-Buffered MSB Radix + L1-Hot 12+12 / 11+11 LSD
//    Zero O(N) scratch allocation (<= 512 KiB reused scratch -> <= 15.6 MiB RSS)
//    Fused Phase 3+4 eliminates the entire 16 MiB backward memmove pass!
// ===========================================================================

@inline
fn copy256_simd(dst: i64, src: i64) {
    let v0 = __mem.load_u8x32(src, 0)
    let v1 = __mem.load_u8x32(src, 32)
    let v2 = __mem.load_u8x32(src, 64)
    let v3 = __mem.load_u8x32(src, 96)
    let v4 = __mem.load_u8x32(src, 128)
    let v5 = __mem.load_u8x32(src, 160)
    let v6 = __mem.load_u8x32(src, 192)
    let v7 = __mem.load_u8x32(src, 224)
    __mem.store_u8x32(dst, 0, v0)
    __mem.store_u8x32(dst, 32, v1)
    __mem.store_u8x32(dst, 64, v2)
    __mem.store_u8x32(dst, 96, v3)
    __mem.store_u8x32(dst, 128, v4)
    __mem.store_u8x32(dst, 160, v5)
    __mem.store_u8x32(dst, 192, v6)
    __mem.store_u8x32(dst, 224, v7)
}

/// Overlap-safe backward SIMD move for `dst > src` with `nbytes` a multiple of 128.
@inline
fn move_bwd_128_simd(dst: i64, src: i64, nbytes: i64) {
    var k = nbytes
    while k > 0 {
        k -= 128
        let s = src + k
        let d = dst + k
        let v0 = __mem.load_u8x32(s, 0)
        let v1 = __mem.load_u8x32(s, 32)
        let v2 = __mem.load_u8x32(s, 64)
        let v3 = __mem.load_u8x32(s, 96)
        __mem.store_u8x32(d, 0, v0)
        __mem.store_u8x32(d, 32, v1)
        __mem.store_u8x32(d, 64, v2)
        __mem.store_u8x32(d, 96, v3)
    }
}

/// Fast forward SIMD copy for non-overlapping regions of `count` `i64`s.
@inline
fn copy_i64_fast(dst: i64, src: i64, count: i64) {
    var off: i64 = 0
    let nbytes = count << 3
    while off + 256 <= nbytes {
        copy256_simd(dst + off, src + off)
        off += 256
    }
    while off + 32 <= nbytes {
        __mem.store_u8x32(dst + off, 0, __mem.load_u8x32(src + off, 0))
        off += 32
    }
    while off < nbytes {
        __mem.store_i64(dst + off, __mem.load_i64(src + off))
        off += 8
    }
}

/// Zeroes `nbytes` (a multiple of 256) using 256-bit AVX2 stores.
@inline
fn zero_simd_256(dst: i64, nbytes: i64) {
    let z = u8x32.zero()
    var off: i64 = 0
    while off < nbytes {
        let p = dst + off
        __mem.store_u8x32(p, 0, z)
        __mem.store_u8x32(p, 32, z)
        __mem.store_u8x32(p, 64, z)
        __mem.store_u8x32(p, 96, z)
        __mem.store_u8x32(p, 128, z)
        __mem.store_u8x32(p, 160, z)
        __mem.store_u8x32(p, 192, z)
        __mem.store_u8x32(p, 224, z)
        off += 256
    }
}

@hot
fn raw_insertion_sort_asc(base: i64, n: i64) {
    if n <= 1 { return }
    var cur: i64 = 1
    while cur < n {
        let val = __mem.load_i64(base + (cur << 3))
        if val < __mem.load_i64(base + ((cur - 1) << 3)) {
            var sift = cur
            if val < __mem.load_i64(base) {
                while sift > 0 {
                    __mem.store_i64(base + (sift << 3), __mem.load_i64(base + ((sift - 1) << 3)))
                    sift -= 1
                }
                __mem.store_i64(base, val)
            } else {
                while true {
                    let prev = __mem.load_i64(base + ((sift - 1) << 3))
                    if !(val < prev) { break }
                    __mem.store_i64(base + (sift << 3), prev)
                    sift -= 1
                }
                __mem.store_i64(base + (sift << 3), val)
            }
        }
        cur += 1
    }
}

/// L1-hot 2-pass 11+11-bit LSD radix sort for keys agreeing above bit 21 (`<= 22` varying bits).
/// Uses `2 x 2048 x u32 = 16 KiB` L1d-resident histograms.
@hot
fn lsd_radix_11_11(base: i64, n: i64, tmp_ptr: i64, hist_ptr: i64) {
    if n <= 48 {
        raw_insertion_sort_asc(base, n)
        return
    }
    let h0 = hist_ptr
    let h1 = hist_ptr + 8192
    zero_simd_256(hist_ptr, 16384)

    var i: i64 = 0
    while i < n {
        let x = __mem.load_i64(base + (i << 3))
        let d0 = x & 2047
        let d1 = (x >> 11) & 2047
        __mem.store_u32(h0 + (d0 << 2), __mem.load_u32(h0 + (d0 << 2)) + 1)
        __mem.store_u32(h1 + (d1 << 2), __mem.load_u32(h1 + (d1 << 2)) + 1)
        i += 1
    }

    var s0: i64 = 0
    var s1: i64 = 0
    var act0 = true
    var act1 = true
    var k: i64 = 0
    while k < 2048 {
        let c0 = __mem.load_u32(h0 + (k << 2))
        if c0 == n { act0 = false }
        __mem.store_u32(h0 + (k << 2), s0)
        s0 += c0
        let c1 = __mem.load_u32(h1 + (k << 2))
        if c1 == n { act1 = false }
        __mem.store_u32(h1 + (k << 2), s1)
        s1 += c1
        k += 1
    }

    if act0 && act1 {
        i = 0
        while i < n {
            let x = __mem.load_i64(base + (i << 3))
            let d = x & 2047
            let pos = __mem.load_u32(h0 + (d << 2))
            __mem.store_u32(h0 + (d << 2), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        i = 0
        while i < n {
            let x = __mem.load_i64(tmp_ptr + (i << 3))
            let d = (x >> 11) & 2047
            let pos = __mem.load_u32(h1 + (d << 2))
            __mem.store_u32(h1 + (d << 2), pos + 1)
            __mem.store_i64(base + (pos << 3), x)
            i += 1
        }
    } else if act0 {
        i = 0
        while i < n {
            let x = __mem.load_i64(base + (i << 3))
            let d = x & 2047
            let pos = __mem.load_u32(h0 + (d << 2))
            __mem.store_u32(h0 + (d << 2), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        copy_i64_fast(base, tmp_ptr, n)
    } else if act1 {
        i = 0
        while i < n {
            let x = __mem.load_i64(base + (i << 3))
            let d = (x >> 11) & 2047
            let pos = __mem.load_u32(h1 + (d << 2))
            __mem.store_u32(h1 + (d << 2), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        copy_i64_fast(base, tmp_ptr, n)
    }
}

/// L1-hot 2-pass 12+12-bit LSD radix sort for keys agreeing above bit 23 (`<= 24` varying bits).
/// Uses `2 x 4096 x u32 = 32 KiB` L1d-resident histograms; zero final memcpy.
@hot
fn lsd_radix_12_12(base: i64, n: i64, tmp_ptr: i64, hist_ptr: i64) {
    if n <= 48 {
        raw_insertion_sort_asc(base, n)
        return
    }
    let h0 = hist_ptr
    let h1 = hist_ptr + 16384
    zero_simd_256(hist_ptr, 32768)

    var i: i64 = 0
    while i < n {
        let x = __mem.load_i64(base + (i << 3))
        let d0 = x & 4095
        let d1 = (x >> 12) & 4095
        __mem.store_u32(h0 + (d0 << 2), __mem.load_u32(h0 + (d0 << 2)) + 1)
        __mem.store_u32(h1 + (d1 << 2), __mem.load_u32(h1 + (d1 << 2)) + 1)
        i += 1
    }

    var s0: i64 = 0
    var s1: i64 = 0
    var act0 = true
    var act1 = true
    var k: i64 = 0
    while k < 4096 {
        let c0 = __mem.load_u32(h0 + (k << 2))
        if c0 == n { act0 = false }
        __mem.store_u32(h0 + (k << 2), s0)
        s0 += c0
        let c1 = __mem.load_u32(h1 + (k << 2))
        if c1 == n { act1 = false }
        __mem.store_u32(h1 + (k << 2), s1)
        s1 += c1
        k += 1
    }

    if act0 && act1 {
        i = 0
        while i < n {
            let x = __mem.load_i64(base + (i << 3))
            let d = x & 4095
            let pos = __mem.load_u32(h0 + (d << 2))
            __mem.store_u32(h0 + (d << 2), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        i = 0
        while i < n {
            let x = __mem.load_i64(tmp_ptr + (i << 3))
            let d = (x >> 12) & 4095
            let pos = __mem.load_u32(h1 + (d << 2))
            __mem.store_u32(h1 + (d << 2), pos + 1)
            __mem.store_i64(base + (pos << 3), x)
            i += 1
        }
    } else if act0 {
        i = 0
        while i < n {
            let x = __mem.load_i64(base + (i << 3))
            let d = x & 4095
            let pos = __mem.load_u32(h0 + (d << 2))
            __mem.store_u32(h0 + (d << 2), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        copy_i64_fast(base, tmp_ptr, n)
    } else if act1 {
        i = 0
        while i < n {
            let x = __mem.load_i64(base + (i << 3))
            let d = (x >> 12) & 4095
            let pos = __mem.load_u32(h1 + (d << 2))
            __mem.store_u32(h1 + (d << 2), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        copy_i64_fast(base, tmp_ptr, n)
    }
}

/// Fused IPS4o Phase 3+4 12+12-bit LSD (`sz <= 65535`):
/// Uses `2 x 4096 x u16 = 16 KiB` histograms (1/3 of Zen 5 L1d!) and reads un-shifted
/// `src_full[0..full_elems)` + `rem_ptr[0..rem_elems)`, scattering Pass 0 into `tmp_ptr`
/// and Pass 1 directly into `dst_final[0..n)` (eliminating the entire 16 MiB backward memmove!).
/// Packs `counts = (full_elems << 6) | rem_elems` so all 6 params stay in SysV registers.
@hot
fn lsd_radix_12_12_fused(
    src_full: i64,
    rem_ptr: i64,
    counts: i64,
    dst_final: i64,
    tmp_ptr: i64,
    hist_ptr: i64,
) {
    let full_elems = counts >> 6
    let rem_elems = counts & 63
    let n = full_elems + rem_elems
    let h0 = hist_ptr
    let h1 = hist_ptr + 8192
    zero_simd_256(hist_ptr, 16384)

    // Histogram pass over full blocks (multiple of 32 -> 4x unrolled, low register pressure)
    var i: i64 = 0
    while i < full_elems {
        let p = src_full + (i << 3)

        let x0 = __mem.load_i64(p, 0)
        let a0 = x0 & 4095
        let b0 = (x0 >> 12) & 4095
        __mem.store_u16(h0 + (a0 << 1), __mem.load_u16(h0 + (a0 << 1)) + 1)
        __mem.store_u16(h1 + (b0 << 1), __mem.load_u16(h1 + (b0 << 1)) + 1)

        let x1 = __mem.load_i64(p, 8)
        let a1 = x1 & 4095
        let b1 = (x1 >> 12) & 4095
        __mem.store_u16(h0 + (a1 << 1), __mem.load_u16(h0 + (a1 << 1)) + 1)
        __mem.store_u16(h1 + (b1 << 1), __mem.load_u16(h1 + (b1 << 1)) + 1)

        let x2 = __mem.load_i64(p, 16)
        let a2 = x2 & 4095
        let b2 = (x2 >> 12) & 4095
        __mem.store_u16(h0 + (a2 << 1), __mem.load_u16(h0 + (a2 << 1)) + 1)
        __mem.store_u16(h1 + (b2 << 1), __mem.load_u16(h1 + (b2 << 1)) + 1)

        let x3 = __mem.load_i64(p, 24)
        let a3 = x3 & 4095
        let b3 = (x3 >> 12) & 4095
        __mem.store_u16(h0 + (a3 << 1), __mem.load_u16(h0 + (a3 << 1)) + 1)
        __mem.store_u16(h1 + (b3 << 1), __mem.load_u16(h1 + (b3 << 1)) + 1)
        i += 4
    }
    i = 0
    while i < rem_elems {
        let x = __mem.load_i64(rem_ptr + (i << 3))
        let a = x & 4095
        let b = (x >> 12) & 4095
        __mem.store_u16(h0 + (a << 1), __mem.load_u16(h0 + (a << 1)) + 1)
        __mem.store_u16(h1 + (b << 1), __mem.load_u16(h1 + (b << 1)) + 1)
        i += 1
    }

    // O(1) constant-pass check: if all `n` elements share a digit, element 0's bin has count `n`
    let first_x = if full_elems > 0 { __mem.load_i64(src_full) } else { __mem.load_i64(rem_ptr) }
    let act0 = __mem.load_u16(h0 + ((first_x & 4095) << 1)) != n
    let act1 = __mem.load_u16(h1 + (((first_x >> 12) & 4095) << 1)) != n

    if act0 && act1 {
        // 4x-unrolled exclusive prefix sums for h0 and h1 (zero branch/cmov per bin!)
        var s0: i64 = 0
        var s1: i64 = 0
        var k: i64 = 0
        while k < 4096 {
            let off = k << 1
            let p0 = h0 + off
            let p1 = h1 + off

            let c00 = __mem.load_u16(p0, 0); __mem.store_u16(p0, 0, s0); s0 += c00
            let c01 = __mem.load_u16(p0, 2); __mem.store_u16(p0, 2, s0); s0 += c01
            let c02 = __mem.load_u16(p0, 4); __mem.store_u16(p0, 4, s0); s0 += c02
            let c03 = __mem.load_u16(p0, 6); __mem.store_u16(p0, 6, s0); s0 += c03

            let c10 = __mem.load_u16(p1, 0); __mem.store_u16(p1, 0, s1); s1 += c10
            let c11 = __mem.load_u16(p1, 2); __mem.store_u16(p1, 2, s1); s1 += c11
            let c12 = __mem.load_u16(p1, 4); __mem.store_u16(p1, 4, s1); s1 += c12
            let c13 = __mem.load_u16(p1, 6); __mem.store_u16(p1, 6, s1); s1 += c13
            k += 4
        }

        // Pass 0 (bits 0..11): un-shifted source + remainder -> tmp_ptr
        i = 0
        while i < full_elems {
            let p = src_full + (i << 3)

            let x0 = __mem.load_i64(p, 0)
            let d0 = x0 & 4095
            let o0 = __mem.load_u16(h0 + (d0 << 1))
            __mem.store_u16(h0 + (d0 << 1), o0 + 1)
            __mem.store_i64(tmp_ptr + (o0 << 3), x0)

            let x1 = __mem.load_i64(p, 8)
            let d1 = x1 & 4095
            let o1 = __mem.load_u16(h0 + (d1 << 1))
            __mem.store_u16(h0 + (d1 << 1), o1 + 1)
            __mem.store_i64(tmp_ptr + (o1 << 3), x1)

            let x2 = __mem.load_i64(p, 16)
            let d2 = x2 & 4095
            let o2 = __mem.load_u16(h0 + (d2 << 1))
            __mem.store_u16(h0 + (d2 << 1), o2 + 1)
            __mem.store_i64(tmp_ptr + (o2 << 3), x2)

            let x3 = __mem.load_i64(p, 24)
            let d3 = x3 & 4095
            let o3 = __mem.load_u16(h0 + (d3 << 1))
            __mem.store_u16(h0 + (d3 << 1), o3 + 1)
            __mem.store_i64(tmp_ptr + (o3 << 3), x3)
            i += 4
        }
        i = 0
        while i < rem_elems {
            let x = __mem.load_i64(rem_ptr + (i << 3))
            let d = x & 4095
            let pos = __mem.load_u16(h0 + (d << 1))
            __mem.store_u16(h0 + (d << 1), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }

        // Pass 1 (bits 12..23): tmp_ptr -> dst_final directly!
        i = 0
        let n4 = n & -4
        while i < n4 {
            let p = tmp_ptr + (i << 3)

            let x0 = __mem.load_i64(p, 0)
            let d0 = (x0 >> 12) & 4095
            let o0 = __mem.load_u16(h1 + (d0 << 1))
            __mem.store_u16(h1 + (d0 << 1), o0 + 1)
            __mem.store_i64(dst_final + (o0 << 3), x0)

            let x1 = __mem.load_i64(p, 8)
            let d1 = (x1 >> 12) & 4095
            let o1 = __mem.load_u16(h1 + (d1 << 1))
            __mem.store_u16(h1 + (d1 << 1), o1 + 1)
            __mem.store_i64(dst_final + (o1 << 3), x1)

            let x2 = __mem.load_i64(p, 16)
            let d2 = (x2 >> 12) & 4095
            let o2 = __mem.load_u16(h1 + (d2 << 1))
            __mem.store_u16(h1 + (d2 << 1), o2 + 1)
            __mem.store_i64(dst_final + (o2 << 3), x2)

            let x3 = __mem.load_i64(p, 24)
            let d3 = (x3 >> 12) & 4095
            let o3 = __mem.load_u16(h1 + (d3 << 1))
            __mem.store_u16(h1 + (d3 << 1), o3 + 1)
            __mem.store_i64(dst_final + (o3 << 3), x3)
            i += 4
        }
        while i < n {
            let x = __mem.load_i64(tmp_ptr + (i << 3))
            let d = (x >> 12) & 4095
            let pos = __mem.load_u16(h1 + (d << 1))
            __mem.store_u16(h1 + (d << 1), pos + 1)
            __mem.store_i64(dst_final + (pos << 3), x)
            i += 1
        }
        return
    }

    if act0 {
        var s0: i64 = 0
        var k: i64 = 0
        while k < 4096 {
            let c0 = __mem.load_u16(h0 + (k << 1))
            __mem.store_u16(h0 + (k << 1), s0)
            s0 += c0
            k += 1
        }
        i = 0
        while i < full_elems {
            let x = __mem.load_i64(src_full + (i << 3))
            let d = x & 4095
            let pos = __mem.load_u16(h0 + (d << 1))
            __mem.store_u16(h0 + (d << 1), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        i = 0
        while i < rem_elems {
            let x = __mem.load_i64(rem_ptr + (i << 3))
            let d = x & 4095
            let pos = __mem.load_u16(h0 + (d << 1))
            __mem.store_u16(h0 + (d << 1), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        copy_i64_fast(dst_final, tmp_ptr, n)
        return
    }

    if act1 {
        var s1: i64 = 0
        var k: i64 = 0
        while k < 4096 {
            let c1 = __mem.load_u16(h1 + (k << 1))
            __mem.store_u16(h1 + (k << 1), s1)
            s1 += c1
            k += 1
        }
        i = 0
        while i < full_elems {
            let x = __mem.load_i64(src_full + (i << 3))
            let d = (x >> 12) & 4095
            let pos = __mem.load_u16(h1 + (d << 1))
            __mem.store_u16(h1 + (d << 1), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        i = 0
        while i < rem_elems {
            let x = __mem.load_i64(rem_ptr + (i << 3))
            let d = (x >> 12) & 4095
            let pos = __mem.load_u16(h1 + (d << 1))
            __mem.store_u16(h1 + (d << 1), pos + 1)
            __mem.store_i64(tmp_ptr + (pos << 3), x)
            i += 1
        }
        copy_i64_fast(dst_final, tmp_ptr, n)
        return
    }

    // Both passes constant: all elements in bucket are identical!
    if full_elems > 0 && dst_final != src_full {
        move_bwd_128_simd(dst_final, src_full, full_elems << 3)
    }
    if rem_elems > 0 {
        copy_i64_fast(dst_final + (full_elems << 3), rem_ptr, rem_elems)
    }
}

/// L2-resident multi-pass LSD radix sort for general sub-buckets `<= 65536` elements (`<= 512 KiB`).
/// Skips constant bytes and dispatches to 11+11 or 12+12 when `n > 2048` and varying bits fit.
@hot
fn lsd_radix_small(base: i64, n: i64, max_shift: i64, tmp_ptr: i64, hist_ptr: i64) {
    if n <= 48 {
        raw_insertion_sort_asc(base, n)
        return
    }
    let first = __mem.load_i64(base)
    var prev = first
    var sorted = true
    var diff_or: i64 = 0
    var i: i64 = 1
    while i < n {
        let x = __mem.load_i64(base + (i << 3))
        if prev > x { sorted = false }
        prev = x
        diff_or = diff_or | (x ^ first)
        i += 1
    }
    if sorted || diff_or == 0 { return }

    let top_bit = 63 - bits.clz(diff_or)
    if n > 2048 {
        if top_bit <= 21 {
            lsd_radix_11_11(base, n, tmp_ptr, hist_ptr)
            return
        }
        if top_bit <= 23 {
            lsd_radix_12_12(base, n, tmp_ptr, hist_ptr)
            return
        }
    }

    // Reuse `hist_ptr + 8192` (8-bit LSD uses <= 8 KiB of the 32 KiB hist_ptr) for active shifts
    let shifts_p = hist_ptr + 8192
    var n_passes: i64 = 0
    var lim = top_bit & -8
    if max_shift < lim { lim = max_shift }
    var s: i64 = 0
    while s <= lim {
        if ((diff_or >> s) & 255) != 0 {
            __mem.store_i64(shifts_p + (n_passes << 3), s)
            n_passes += 1
        }
        s += 8
    }
    if n_passes == 0 { return }

    zero_simd_256(hist_ptr, n_passes << 10)
    i = 0
    while i < n {
        let u = __mem.load_i64(base + (i << 3)) ^ SIGN_BIT
        var p: i64 = 0
        while p < n_passes {
            let sh = __mem.load_i64(shifts_p + (p << 3))
            let d = (u >> sh) & 255
            let off = (p << 10) + (d << 2)
            __mem.store_u32(hist_ptr + off, __mem.load_u32(hist_ptr + off) + 1)
            p += 1
        }
        i += 1
    }

    var in_tmp = false
    var p: i64 = 0
    while p < n_passes {
        let hp = hist_ptr + (p << 10)
        var off_sum: i64 = 0
        var k: i64 = 0
        while k < 256 {
            let c = __mem.load_u32(hp + (k << 2))
            __mem.store_u32(hp + (k << 2), off_sum)
            off_sum += c
            k += 1
        }
        let src_p = if in_tmp { tmp_ptr } else { base }
        let dst_p = if in_tmp { base } else { tmp_ptr }
        let sh = __mem.load_i64(shifts_p + (p << 3))
        i = 0
        while i < n {
            let x = __mem.load_i64(src_p + (i << 3))
            let d = ((x ^ SIGN_BIT) >> sh) & 255
            let pos = __mem.load_u32(hp + (d << 2))
            __mem.store_u32(hp + (d << 2), pos + 1)
            __mem.store_i64(dst_p + (pos << 3), x)
            i += 1
        }
        in_tmp = !in_tmp
        p += 1
    }
    if in_tmp {
        copy_i64_fast(base, tmp_ptr, n)
    }
}

/// Leaf Phase 1 for `ips4o_msd_256`: zero calls -> all 13 GPRs available, zero spills!
@hot
fn ips4o_classify_256(ptr: i64, n: i64, shift: i64, stage_p: i64, owner_p: i64, meta_p: i64) {
    let bptr_p = meta_p
    let out_blk_p = meta_p + 2048
    var d: i64 = 0
    while d < 256 {
        __mem.store_i64(bptr_p + (d << 3), stage_p + (d << 8))
        __mem.store_u32(out_blk_p + (d << 2), 0)
        d += 1
    }

    let sign_xor = if shift == 56 { 128 } else { 0 }
    var wblk: i64 = 0
    var wptr = ptr
    var rptr = ptr
    let end_ptr = ptr + (n << 3)
    while rptr < end_ptr {
        let x = __mem.load_i64(rptr)
        rptr += 8
        let bk = ((x >> shift) ^ sign_xor) & 255
        let wp = __mem.load_i64(bptr_p + (bk << 3))
        __mem.store_i64(wp, x)
        let nwp = wp + 8
        __mem.store_i64(bptr_p + (bk << 3), nwp)
        if (nwp & 255) != 0 { continue }
        let blk_src = nwp - 256
        copy256_simd(wptr, blk_src)
        __mem.store_u8(owner_p + wblk, bk)
        wblk += 1
        wptr += 256
        __mem.store_u32(out_blk_p + (bk << 2), __mem.load_u32(out_blk_p + (bk << 2)) + 1)
        __mem.store_i64(bptr_p + (bk << 3), blk_src)
    }
}

/// Leaf Phase 2 for `ips4o_msd_256`: carries the active 256B block entirely in 8 YMM registers!
@hot
fn ips4o_permute_256(ptr: i64, owner_p: i64, meta_p: i64) {
    let out_blk_p = meta_p + 2048
    let blk_start_p = meta_p + 3072
    let blk_cur_p = meta_p + 5120
    let blk_end_p = meta_p + 7168

    var boff: i64 = 0
    var d: i64 = 0
    while d < 256 {
        let cnt = __mem.load_u32(out_blk_p + (d << 2))
        __mem.store_i64(blk_start_p + (d << 3), boff)
        __mem.store_i64(blk_cur_p + (d << 3), boff)
        boff += cnt
        __mem.store_i64(blk_end_p + (d << 3), boff)
        d += 1
    }

    d = 0
    while d < 256 {
        var cur = __mem.load_i64(blk_cur_p + (d << 3))
        let bend = __mem.load_i64(blk_end_p + (d << 3))
        while cur < bend {
            var dst = __mem.load_u8(owner_p + cur)
            if dst == d {
                cur += 1
            } else {
                let c_addr = ptr + (cur << 8)
                var c0 = __mem.load_u8x32(c_addr, 0)
                var c1 = __mem.load_u8x32(c_addr, 32)
                var c2 = __mem.load_u8x32(c_addr, 64)
                var c3 = __mem.load_u8x32(c_addr, 96)
                var c4 = __mem.load_u8x32(c_addr, 128)
                var c5 = __mem.load_u8x32(c_addr, 160)
                var c6 = __mem.load_u8x32(c_addr, 192)
                var c7 = __mem.load_u8x32(c_addr, 224)
                while true {
                    let target = __mem.load_i64(blk_cur_p + (dst << 3))
                    __mem.store_i64(blk_cur_p + (dst << 3), target + 1)
                    let next_dst = __mem.load_u8(owner_p + target)
                    let t_addr = ptr + (target << 8)
                    let t0 = __mem.load_u8x32(t_addr, 0)
                    let t1 = __mem.load_u8x32(t_addr, 32)
                    let t2 = __mem.load_u8x32(t_addr, 64)
                    let t3 = __mem.load_u8x32(t_addr, 96)
                    __mem.store_u8x32(t_addr, 0, c0)
                    __mem.store_u8x32(t_addr, 32, c1)
                    __mem.store_u8x32(t_addr, 64, c2)
                    __mem.store_u8x32(t_addr, 96, c3)
                    c0 = t0; c1 = t1; c2 = t2; c3 = t3
                    let t4 = __mem.load_u8x32(t_addr, 128)
                    let t5 = __mem.load_u8x32(t_addr, 160)
                    let t6 = __mem.load_u8x32(t_addr, 192)
                    let t7 = __mem.load_u8x32(t_addr, 224)
                    __mem.store_u8x32(t_addr, 128, c4)
                    __mem.store_u8x32(t_addr, 160, c5)
                    __mem.store_u8x32(t_addr, 192, c6)
                    __mem.store_u8x32(t_addr, 224, c7)
                    c4 = t4; c5 = t5; c6 = t6; c7 = t7
                    __mem.store_u8(owner_p + target, dst)
                    dst = next_dst
                    if dst == d { break }
                }
                __mem.store_u8x32(c_addr, 0, c0)
                __mem.store_u8x32(c_addr, 32, c1)
                __mem.store_u8x32(c_addr, 64, c2)
                __mem.store_u8x32(c_addr, 96, c3)
                __mem.store_u8x32(c_addr, 128, c4)
                __mem.store_u8x32(c_addr, 160, c5)
                __mem.store_u8x32(c_addr, 192, c6)
                __mem.store_u8x32(c_addr, 224, c7)
                __mem.store_u8(owner_p + cur, d)
                cur += 1
            }
        }
        __mem.store_i64(blk_cur_p + (d << 3), bend)
        d += 1
    }
}

/// General IPS4o 256-bucket L2-buffered in-place MSB radix sort for `n > 65536` and `top_bit > 30`
/// (also used as the skewed-bucket fallback for `ips4o_msd_128_31bit`).
/// Reuses the single `<= 512 KiB` `tmp_ptr` for its 64 KiB staging buffer and owner array!
@hot
fn ips4o_msd_256(ptr: i64, n: i64, shift: i64, tmp_ptr: i64, tmp_cap: i64, hist_ptr: i64) {
    if n <= 48 || shift < 0 {
        raw_insertion_sort_asc(ptr, n)
        return
    }
    if n <= tmp_cap {
        if shift <= 16 && n > 2048 {
            lsd_radix_12_12(ptr, n, tmp_ptr, hist_ptr)
        } else {
            lsd_radix_small(ptr, n, shift, tmp_ptr, hist_ptr)
        }
        return
    }

    let max_blks = n >> 5
    let tmp_bytes = tmp_cap << 3
    // Reuse first 64 KiB (256B-aligned) of `tmp_ptr` for `stage[256][32]`
    let stage_p = (tmp_ptr + 255) & -256
    let stage_end = stage_p + 65536
    let rem_tmp = (tmp_ptr + tmp_bytes) - stage_end

    var owner_alloc = Bytes.new()
    var owner_p = stage_end
    if max_blks > rem_tmp {
        owner_alloc = Bytes.with_capacity(max_blks)
        owner_p = __mem.load_i64(__mem.ptr_of(owner_alloc), 0)
    }

    // Single stack arena -> derived non-alloca base pointer (13.5 KiB)
    let meta_raw = __mem.stack_alloc(13376)
    let meta_p = (meta_raw + 63) & -64
    let bptr_p = meta_p
    let out_blk_p = meta_p + 2048
    let blk_start_p = meta_p + 3072
    let final_start_p = meta_p + 9216
    let final_cnt_p = meta_p + 11264

    // Phases 1 & 2 in zero-spill leaf helpers!
    ips4o_classify_256(ptr, n, shift, stage_p, owner_p, meta_p)
    ips4o_permute_256(ptr, owner_p, meta_p)

    // Phase 3: Linear backward SIMD right-shift + append `< 32` remainders
    var foff: i64 = 0
    var d: i64 = 0
    while d < 256 {
        let full = __mem.load_u32(out_blk_p + (d << 2)) << 5
        let rem = (__mem.load_i64(bptr_p + (d << 3)) - (stage_p + (d << 8))) >> 3
        __mem.store_i64(final_start_p + (d << 3), foff)
        __mem.store_i64(final_cnt_p + (d << 3), full + rem)
        foff += full + rem
        d += 1
    }

    d = 255
    while d >= 0 {
        let full = __mem.load_u32(out_blk_p + (d << 2)) << 5
        let sz = __mem.load_i64(final_cnt_p + (d << 3))
        if sz > 0 {
            let src_off = __mem.load_i64(blk_start_p + (d << 3)) << 5
            let dst_off = __mem.load_i64(final_start_p + (d << 3))
            if full > 0 && dst_off != src_off {
                move_bwd_128_simd(ptr + (dst_off << 3), ptr + (src_off << 3), full << 3)
            }
            let rem = sz - full
            if rem > 0 {
                copy_i64_fast(ptr + ((dst_off + full) << 3), stage_p + (d << 8), rem)
            }
        }
        d -= 1
    }

    // Phase 4: Sort every sub-bucket (now `tmp_ptr` is 100% free!)
    if shift > 0 {
        let next_shift = shift - 8
        d = 0
        while d < 256 {
            let sz = __mem.load_i64(final_cnt_p + (d << 3))
            if sz > 1 {
                let ba = ptr + (__mem.load_i64(final_start_p + (d << 3)) << 3)
                if sz <= 48 {
                    raw_insertion_sort_asc(ba, sz)
                } else if sz <= tmp_cap {
                    if next_shift <= 16 && sz > 2048 {
                        lsd_radix_12_12(ba, sz, tmp_ptr, hist_ptr)
                    } else {
                        lsd_radix_small(ba, sz, next_shift, tmp_ptr, hist_ptr)
                    }
                } else {
                    ips4o_msd_256(ba, sz, next_shift, tmp_ptr, tmp_cap, hist_ptr)
                }
            }
            d += 1
        }
    }
}

/// Leaf Phase 1 for `ips4o_msd_128_31bit`: zero calls -> all 13 GPRs available, zero spills!
@hot
fn ips4o_classify_128(ptr: i64, n: i64, stage_p: i64, owner_p: i64) {
    let bptr_p = stage_p + 65536
    let out_blk_p = stage_p + 66560

    var d: i64 = 0
    while d < 128 {
        __mem.store_i64(bptr_p + (d << 3), stage_p + (d << 8))
        __mem.store_u32(out_blk_p + (d << 2), 0)
        d += 1
    }

    var wblk: i64 = 0
    var wptr = ptr
    var rptr = ptr
    let end_ptr = ptr + (n << 3)
    while rptr < end_ptr {
        let x = __mem.load_i64(rptr)
        rptr += 8
        let bk = (x >> 24) & 127
        let wp = __mem.load_i64(bptr_p + (bk << 3))
        __mem.store_i64(wp, x)
        let nwp = wp + 8
        __mem.store_i64(bptr_p + (bk << 3), nwp)
        if (nwp & 255) != 0 { continue }
        let blk_src = nwp - 256
        copy256_simd(wptr, blk_src)
        __mem.store_u8(owner_p + wblk, bk)
        wblk += 1
        wptr += 256
        __mem.store_u32(out_blk_p + (bk << 2), __mem.load_u32(out_blk_p + (bk << 2)) + 1)
        __mem.store_i64(bptr_p + (bk << 3), blk_src)
    }
}

/// Leaf Phase 2 for `ips4o_msd_128_31bit`: keeps carried 256B block entirely in 8 YMM registers!
@hot
fn ips4o_permute_128(ptr: i64, stage_p: i64, owner_p: i64) {
    let out_blk_p = stage_p + 66560
    let blk_start_p = stage_p + 67072
    let blk_cur_p = stage_p + 68096
    let blk_end_p = stage_p + 69120

    var boff: i64 = 0
    var d: i64 = 0
    while d < 128 {
        let cnt = __mem.load_u32(out_blk_p + (d << 2))
        __mem.store_i64(blk_start_p + (d << 3), boff)
        __mem.store_i64(blk_cur_p + (d << 3), boff)
        boff += cnt
        __mem.store_i64(blk_end_p + (d << 3), boff)
        d += 1
    }

    d = 0
    while d < 128 {
        var cur = __mem.load_i64(blk_cur_p + (d << 3))
        let bend = __mem.load_i64(blk_end_p + (d << 3))
        while cur < bend {
            var dst = __mem.load_u8(owner_p + cur)
            if dst == d {
                cur += 1
            } else {
                let c_addr = ptr + (cur << 8)
                var c0 = __mem.load_u8x32(c_addr, 0)
                var c1 = __mem.load_u8x32(c_addr, 32)
                var c2 = __mem.load_u8x32(c_addr, 64)
                var c3 = __mem.load_u8x32(c_addr, 96)
                var c4 = __mem.load_u8x32(c_addr, 128)
                var c5 = __mem.load_u8x32(c_addr, 160)
                var c6 = __mem.load_u8x32(c_addr, 192)
                var c7 = __mem.load_u8x32(c_addr, 224)
                while true {
                    let target = __mem.load_i64(blk_cur_p + (dst << 3))
                    __mem.store_i64(blk_cur_p + (dst << 3), target + 1)
                    let next_dst = __mem.load_u8(owner_p + target)
                    let t_addr = ptr + (target << 8)
                    let t0 = __mem.load_u8x32(t_addr, 0)
                    let t1 = __mem.load_u8x32(t_addr, 32)
                    let t2 = __mem.load_u8x32(t_addr, 64)
                    let t3 = __mem.load_u8x32(t_addr, 96)
                    __mem.store_u8x32(t_addr, 0, c0)
                    __mem.store_u8x32(t_addr, 32, c1)
                    __mem.store_u8x32(t_addr, 64, c2)
                    __mem.store_u8x32(t_addr, 96, c3)
                    c0 = t0
                    c1 = t1
                    c2 = t2
                    c3 = t3
                    let t4 = __mem.load_u8x32(t_addr, 128)
                    let t5 = __mem.load_u8x32(t_addr, 160)
                    let t6 = __mem.load_u8x32(t_addr, 192)
                    let t7 = __mem.load_u8x32(t_addr, 224)
                    __mem.store_u8x32(t_addr, 128, c4)
                    __mem.store_u8x32(t_addr, 160, c5)
                    __mem.store_u8x32(t_addr, 192, c6)
                    __mem.store_u8x32(t_addr, 224, c7)
                    c4 = t4
                    c5 = t5
                    c6 = t6
                    c7 = t7
                    __mem.store_u8(owner_p + target, dst)
                    dst = next_dst
                    if dst == d { break }
                }
                __mem.store_u8x32(c_addr, 0, c0)
                __mem.store_u8x32(c_addr, 32, c1)
                __mem.store_u8x32(c_addr, 64, c2)
                __mem.store_u8x32(c_addr, 96, c3)
                __mem.store_u8x32(c_addr, 128, c4)
                __mem.store_u8x32(c_addr, 160, c5)
                __mem.store_u8x32(c_addr, 192, c6)
                __mem.store_u8x32(c_addr, 224, c7)
                __mem.store_u8(owner_p + cur, d)
                cur += 1
            }
        }
        __mem.store_i64(blk_cur_p + (d << 3), bend)
        d += 1
    }
}

/// L1-resident 128-way IPS4o (`buf[128][32] = 32 KiB`) + Fused Phase 3+4 12+12-bit LSD finish
/// for `n > 65536` with `top_bit <= 30` (<= 31 varying bits, e.g. 31-bit non-negative keys).
@hot
fn ips4o_msd_128_31bit(ptr: i64, n: i64, tmp_ptr: i64, tmp_cap: i64) {
    let max_blks = n >> 5
    let tmp_bytes = tmp_cap << 3

    // Reuse `tmp_ptr` for `owner_p` during Phases 1-2 when `max_blks <= 512 KiB` (n <= 16.7M)!
    var owner_alloc = Bytes.new()
    var owner_p = tmp_ptr
    if max_blks > tmp_bytes {
        owner_alloc = Bytes.with_capacity(max_blks)
        owner_p = __mem.load_i64(__mem.ptr_of(owner_alloc), 0)
    }

    // Single aligned stack arena (72.5 KiB):
    //   [0..32768)      stage_p     (128 x 256B, 256B-aligned)
    //   [32768..65536)  hist_p      (2 x 4096 x u32)
    //   [65536..66560)  bptr_p      (128 x i64)
    //   [66560..67072)  out_blk_p   (128 x u32)
    //   [67072..68096)  blk_start_p (128 x i64)
    //   [68096..69120)  blk_cur_p   (128 x i64)
    //   [69120..70144)  blk_end_p   (128 x i64)
    //   [70144..71168)  final_start (128 x i64)
    //   [71168..72192)  final_cnt   (128 x i64)
    let arena_raw = __mem.stack_alloc(72448)
    let stage_p = (arena_raw + 255) & -256
    let hist_p = stage_p + 32768
    let bptr_p = stage_p + 65536
    let out_blk_p = stage_p + 66560
    let blk_start_p = stage_p + 67072
    let final_start_p = stage_p + 70144
    let final_cnt_p = stage_p + 71168

    // Phase 1 & 2 in zero-spill leaf helpers!
    ips4o_classify_128(ptr, n, stage_p, owner_p)
    ips4o_permute_128(ptr, stage_p, owner_p)

    // Phase 3+4 FUSED: `owner_p` is now dead -> `tmp_ptr` is free for L2-hot 12+12 LSD!
    // Going `d = 127` down to `0` reads each un-shifted bucket directly into Pass 0 (`tmp_ptr`)
    // and scatters Pass 1 directly into `final_start[d]`, eliminating the 16 MiB backward memmove!
    var foff: i64 = 0
    var d: i64 = 0
    while d < 128 {
        let full = __mem.load_u32(out_blk_p + (d << 2)) << 5
        let rem = (__mem.load_i64(bptr_p + (d << 3)) - (stage_p + (d << 8))) >> 3
        __mem.store_i64(final_start_p + (d << 3), foff)
        __mem.store_i64(final_cnt_p + (d << 3), full + rem)
        foff += full + rem
        d += 1
    }

    var has_big = false
    d = 127
    while d >= 0 {
        let sz = __mem.load_i64(final_cnt_p + (d << 3))
        if sz > 0 {
            let full = __mem.load_u32(out_blk_p + (d << 2)) << 5
            let rem = sz - full
            let src_off = __mem.load_i64(blk_start_p + (d << 3)) << 5
            let dst_off = __mem.load_i64(final_start_p + (d << 3))
            let src_ptr = ptr + (src_off << 3)
            let dst_ptr = ptr + (dst_off << 3)
            let rem_ptr = stage_p + (d << 8)
            if sz > 2048 && sz <= 65535 && sz <= tmp_cap {
                lsd_radix_12_12_fused(src_ptr, rem_ptr, (full << 6) | rem, dst_ptr, tmp_ptr, hist_p)
            } else {
                if full > 0 && dst_off != src_off {
                    move_bwd_128_simd(dst_ptr, src_ptr, full << 3)
                }
                if rem > 0 {
                    copy_i64_fast(dst_ptr + (full << 3), rem_ptr, rem)
                }
                if sz <= 48 {
                    if sz > 1 { raw_insertion_sort_asc(dst_ptr, sz) }
                } else if sz <= tmp_cap {
                    lsd_radix_small(dst_ptr, sz, 16, tmp_ptr, hist_p)
                } else {
                    has_big = true
                }
            }
        }
        d -= 1
    }

    if has_big {
        d = 0
        while d < 128 {
            let sz = __mem.load_i64(final_cnt_p + (d << 3))
            if sz > tmp_cap {
                let ba = ptr + (__mem.load_i64(final_start_p + (d << 3)) << 3)
                ips4o_msd_256(ba, sz, 16, tmp_ptr, tmp_cap, hist_p)
            }
            d += 1
        }
    }
}

@inline
fn reverse_raw_i64(ptr: i64, n: i64) {
    var lo: i64 = 0
    var hi = n - 1
    while lo < hi {
        let a = __mem.load_i64(ptr + (lo << 3))
        let b = __mem.load_i64(ptr + (hi << 3))
        __mem.store_i64(ptr + (lo << 3), b)
        __mem.store_i64(ptr + (hi << 3), a)
        lo += 1
        hi -= 1
    }
}

/// In-place IPS4o MSB + L1-Hot 12+12 / 11+11 LSD Radix Sort for `Vec[i64]` (`n >= 2048`).
fn msb_radix_sort_i64(mut v: Vec[i64], desc_mode: bool) {
    let n = v.len()
    let ptr = __mem.load_i64(__mem.ptr_of(v), 0)

    var is_asc = true
    var is_rev = true
    let first = __mem.load_i64(ptr)
    var prev = first
    var or_diff: i64 = 0
    var i: i64 = 1
    while i < n && (is_asc || is_rev) {
        let x = __mem.load_i64(ptr + (i << 3))
        if prev > x { is_asc = false }
        if prev < x { is_rev = false }
        prev = x
        or_diff = or_diff | (x ^ first)
        i += 1
    }
    if i == n {
        if or_diff == 0 { return }
        if !desc_mode {
            if is_asc { return }
            if is_rev {
                reverse_raw_i64(ptr, n)
                return
            }
        } else {
            if is_rev { return }
            if is_asc {
                reverse_raw_i64(ptr, n)
                return
            }
        }
    } else {
        // Unsorted input: finish `or_diff` at full memory bandwidth with 4-way AVX2 SIMD!
        let vbuf = __mem.stack_alloc(64)
        __mem.store_i64(vbuf, 0, first)
        __mem.store_i64(vbuf, 8, first)
        __mem.store_i64(vbuf, 16, first)
        __mem.store_i64(vbuf, 24, first)
        let vfirst = __mem.load_u8x32(vbuf, 0)
        var acc0 = u8x32.zero()
        var acc1 = u8x32.zero()
        var acc2 = u8x32.zero()
        var acc3 = u8x32.zero()
        while i + 16 <= n {
            let p = ptr + (i << 3)
            acc0 = acc0 | (__mem.load_u8x32(p, 0) ^ vfirst)
            acc1 = acc1 | (__mem.load_u8x32(p, 32) ^ vfirst)
            acc2 = acc2 | (__mem.load_u8x32(p, 64) ^ vfirst)
            acc3 = acc3 | (__mem.load_u8x32(p, 96) ^ vfirst)
            i += 16
        }
        let acc = (acc0 | acc1) | (acc2 | acc3)
        __mem.store_u8x32(vbuf, 32, acc)
        or_diff = or_diff | __mem.load_i64(vbuf, 32) | __mem.load_i64(vbuf, 40) | __mem.load_i64(vbuf, 48) | __mem.load_i64(vbuf, 56)
        while i < n {
            or_diff = or_diff | (__mem.load_i64(ptr + (i << 3)) ^ first)
            i += 1
        }
        if or_diff == 0 { return }
    }

    let top_bit = 63 - bits.clz(or_diff)
    var tmp_cap = n
    if tmp_cap > 65536 { tmp_cap = 65536 }
    var tmp_buf = Bytes.with_capacity(tmp_cap << 3)
    let tmp_ptr = __mem.load_i64(__mem.ptr_of(tmp_buf), 0)

    if n <= 65536 {
        let hist_p = __mem.stack_alloc(32768)
        if top_bit <= 21 {
            lsd_radix_11_11(ptr, n, tmp_ptr, hist_p)
        } else if top_bit <= 23 {
            lsd_radix_12_12(ptr, n, tmp_ptr, hist_p)
        } else {
            lsd_radix_small(ptr, n, top_bit & -8, tmp_ptr, hist_p)
        }
    } else if top_bit <= 30 {
        ips4o_msd_128_31bit(ptr, n, tmp_ptr, tmp_cap)
    } else {
        let hist_p = __mem.stack_alloc(32768)
        ips4o_msd_256(ptr, n, top_bit & -8, tmp_ptr, tmp_cap, hist_p)
    }

    if desc_mode {
        reverse_raw_i64(ptr, n)
    }
}

/// Sorts `v` in ascending order using In-Place 8-bit MSB Radix Sort (`n >= 2048`) + PDQSort.
pub fn asc(mut v: Vec[i64]) {
    let n = v.len()
    if n < 2 { return }
    if n >= RADIX_THRESHOLD {
        msb_radix_sort_i64(mut v, false)
        return
    }
    pdq_loop_i64(mut v, 0, n, log2_floor(n) + 1, true, false)
}

/// Sorts `v` in descending order using In-Place 8-bit MSB Radix Sort (`n >= 2048`) + PDQSort.
pub fn desc(mut v: Vec[i64]) {
    let n = v.len()
    if n < 2 { return }
    if n >= RADIX_THRESHOLD {
        msb_radix_sort_i64(mut v, true)
        return
    }
    pdq_loop_i64(mut v, 0, n, log2_floor(n) + 1, true, true)
}

// ===========================================================================
// 4. Quickselect (`nth_element`) with Median-of-3 / Ninther & Heapsort Guard
// ===========================================================================

/// Partitions `v` in O(N) expected (O(N log N) worst-case) so that `v[k]` holds the
/// `k`-th smallest element (0-indexed), with `v[0..k] <= v[k] <= v[k+1..n]`.
/// Returns `v[k]`, or `0` if `k` is out of range.
pub fn nth_element(mut v: Vec[i64], k: i64) -> i64 {
    let n = v.len()
    if n == 0 || k < 0 || k >= n { return 0 }
    var begin: i64 = 0
    var end: i64 = n
    var bad_allowed = log2_floor(n) + 2
    while true {
        let size = end - begin
        if size <= PDQ_INSERTION_THRESHOLD {
            pdq_insertion_sort_i64(mut v, begin, end, false)
            return v[k]
        }
        let s2 = size >> 1
        if size > PDQ_NINTHER_THRESHOLD {
            sort3_i64(mut v, begin, begin + s2, end - 1, false)
            sort3_i64(mut v, begin + 1, begin + (s2 - 1), end - 2, false)
            sort3_i64(mut v, begin + 2, begin + (s2 + 1), end - 3, false)
            sort3_i64(mut v, begin + (s2 - 1), begin + s2, begin + (s2 + 1), false)
            swap_i64(mut v, begin, begin + s2)
        } else {
            sort3_i64(mut v, begin + s2, begin, end - 1, false)
        }

        // 3-way Dutch National Flag partition around `pivot` so all-equal inputs are O(N)!
        let pivot = v[begin]
        var lt = begin
        var i = begin + 1
        var gt = end - 1
        while i <= gt {
            let cur = v[i]
            if cur < pivot {
                v[i] = v[lt]
                v[lt] = cur
                lt += 1
                i += 1
            } else if cur > pivot {
                v[i] = v[gt]
                v[gt] = cur
                gt -= 1
            } else {
                i += 1
            }
        }

        if k >= lt && k <= gt {
            return v[k]
        }
        if k < lt {
            let new_size = lt - begin
            if new_size > size - (size >> 3) {
                bad_allowed -= 1
                if bad_allowed <= 0 {
                    pdq_heapsort_i64(mut v, begin, lt, false)
                    return v[k]
                }
            }
            end = lt
        } else {
            let new_size = end - (gt + 1)
            if new_size > size - (size >> 3) {
                bad_allowed -= 1
                if bad_allowed <= 0 {
                    pdq_heapsort_i64(mut v, gt + 1, end, false)
                    return v[k]
                }
            }
            begin = gt + 1
        }
    }
    v[k]
}

// ===========================================================================
// 5. IEEE-754 Total-Order Float Sort (`sort_f64_asc` / `sort_f64_desc`)
// ===========================================================================

/// Maps any IEEE-754 `f64` (including `-NaN`, `-Inf`, `-0.0`, `+0.0`, `+Inf`, `+NaN`)
/// bijectively to a signed `i64` preserving exact IEEE-754 totalOrder.
@inline
fn f64_to_sortable_i64(x: f64) -> i64 {
    let b = math.f64_to_bits(x)
    let mask = bits.lshr(b >> 63, 1)
    b ^ mask
}

/// Exact inverse of `f64_to_sortable_i64`.
@inline
fn sortable_i64_to_f64(k: i64) -> f64 {
    let mask = bits.lshr(k >> 63, 1)
    math.f64_from_bits(k ^ mask)
}

@inline
fn swap_f64(mut v: Vec[f64], i: i64, j: i64) {
    let t = v[i]
    v[i] = v[j]
    v[j] = t
}

@inline
fn lt_f64(a: f64, b: f64, desc_mode: bool) -> bool {
    let ka = f64_to_sortable_i64(a)
    let kb = f64_to_sortable_i64(b)
    if desc_mode { ka > kb } else { ka < kb }
}

@inline
fn sort2_f64(mut v: Vec[f64], a: i64, b: i64, desc_mode: bool) {
    if lt_f64(v[b], v[a], desc_mode) {
        swap_f64(mut v, a, b)
    }
}

@inline
fn sort3_f64(mut v: Vec[f64], a: i64, b: i64, c: i64, desc_mode: bool) {
    sort2_f64(mut v, a, b, desc_mode)
    sort2_f64(mut v, b, c, desc_mode)
    sort2_f64(mut v, a, b, desc_mode)
}

fn pdq_insertion_sort_f64(mut v: Vec[f64], begin: i64, end: i64, desc_mode: bool) {
    if end - begin <= 1 { return }
    var cur = begin + 1
    while cur < end {
        let val = v[cur]
        var sift = cur
        while sift > begin && lt_f64(val, v[sift - 1], desc_mode) {
            v[sift] = v[sift - 1]
            sift -= 1
        }
        v[sift] = val
        cur += 1
    }
}

fn pdq_partial_insertion_sort_f64(mut v: Vec[f64], begin: i64, end: i64, desc_mode: bool) -> bool {
    if end - begin <= 1 { return true }
    var limit: i64 = 0
    var cur = begin + 1
    while cur < end {
        let val = v[cur]
        if lt_f64(val, v[cur - 1], desc_mode) {
            var sift = cur
            while sift > begin && lt_f64(val, v[sift - 1], desc_mode) {
                v[sift] = v[sift - 1]
                sift -= 1
            }
            v[sift] = val
            limit += cur - sift
            if limit > 8 { return false }
        }
        cur += 1
    }
    true
}

fn pdq_heapsort_f64(mut v: Vec[f64], begin: i64, end: i64, desc_mode: bool) {
    let n = end - begin
    if n <= 1 { return }
    var i = (n >> 1) - 1
    while i >= 0 {
        var cur = i
        let val = v[begin + cur]
        while true {
            var c = (cur << 1) + 1
            if c >= n { break }
            if c + 1 < n && lt_f64(v[begin + c], v[begin + c + 1], desc_mode) {
                c += 1
            }
            if !lt_f64(val, v[begin + c], desc_mode) { break }
            v[begin + cur] = v[begin + c]
            cur = c
        }
        v[begin + cur] = val
        i -= 1
    }
    var heap_end = n - 1
    while heap_end > 0 {
        let val = v[begin + heap_end]
        v[begin + heap_end] = v[begin]
        var cur: i64 = 0
        while true {
            var c = (cur << 1) + 1
            if c >= heap_end { break }
            if c + 1 < heap_end && lt_f64(v[begin + c], v[begin + c + 1], desc_mode) {
                c += 1
            }
            if !lt_f64(val, v[begin + c], desc_mode) { break }
            v[begin + cur] = v[begin + c]
            cur = c
        }
        v[begin + cur] = val
        heap_end -= 1
    }
}

fn pdq_partition_right_f64(mut v: Vec[f64], begin: i64, end: i64, desc_mode: bool) -> i64 {
    let pivot = v[begin]
    var first = begin + 1
    var last = end
    while first < last && lt_f64(v[first], pivot, desc_mode) {
        first += 1
    }
    while first < last && !lt_f64(v[last - 1], pivot, desc_mode) {
        last -= 1
    }
    let already_part = first >= last
    if !already_part {
        swap_f64(mut v, first, last - 1)
        first += 1
        last -= 1
        while true {
            while first < last && lt_f64(v[first], pivot, desc_mode) { first += 1 }
            while first < last && !lt_f64(v[last - 1], pivot, desc_mode) { last -= 1 }
            if first >= last { break }
            swap_f64(mut v, first, last - 1)
            first += 1
            last -= 1
        }
    }
    let pivot_pos = first - 1
    v[begin] = v[pivot_pos]
    v[pivot_pos] = pivot
    (pivot_pos << 1) | (if already_part { 1 } else { 0 })
}

fn pdq_partition_left_f64(mut v: Vec[f64], begin: i64, end: i64, desc_mode: bool) -> i64 {
    let pivot = v[begin]
    var first = begin + 1
    var last = end
    while first < last && lt_f64(pivot, v[last - 1], desc_mode) {
        last -= 1
    }
    while first < last && !lt_f64(pivot, v[first], desc_mode) {
        first += 1
    }
    while first < last {
        swap_f64(mut v, first, last - 1)
        first += 1
        last -= 1
        while first < last && lt_f64(pivot, v[last - 1], desc_mode) { last -= 1 }
        while first < last && !lt_f64(pivot, v[first], desc_mode) { first += 1 }
    }
    let pivot_pos = first - 1
    v[begin] = v[pivot_pos]
    v[pivot_pos] = pivot
    pivot_pos
}

fn pdq_loop_f64(mut v: Vec[f64], begin0: i64, end0: i64, bad0: i64, leftmost0: bool, desc_mode: bool) {
    var begin = begin0
    var end = end0
    var bad_allowed = bad0
    var leftmost = leftmost0
    while true {
        let size = end - begin
        if size <= PDQ_INSERTION_THRESHOLD {
            pdq_insertion_sort_f64(mut v, begin, end, desc_mode)
            return
        }
        let s2 = size >> 1
        if size > PDQ_NINTHER_THRESHOLD {
            sort3_f64(mut v, begin, begin + s2, end - 1, desc_mode)
            sort3_f64(mut v, begin + 1, begin + (s2 - 1), end - 2, desc_mode)
            sort3_f64(mut v, begin + 2, begin + (s2 + 1), end - 3, desc_mode)
            sort3_f64(mut v, begin + (s2 - 1), begin + s2, begin + (s2 + 1), desc_mode)
            swap_f64(mut v, begin, begin + s2)
        } else {
            sort3_f64(mut v, begin + s2, begin, end - 1, desc_mode)
        }
        if !leftmost && !lt_f64(v[begin - 1], v[begin], desc_mode) {
            begin = pdq_partition_left_f64(mut v, begin, end, desc_mode) + 1
            continue
        }
        let packed = pdq_partition_right_f64(mut v, begin, end, desc_mode)
        let pivot_pos = packed >> 1
        let already_part = (packed & 1) != 0
        let l_size = pivot_pos - begin
        let r_size = end - (pivot_pos + 1)
        let highly_unbalanced = (l_size < (size >> 3)) || (r_size < (size >> 3))
        if highly_unbalanced {
            bad_allowed -= 1
            if bad_allowed <= 0 {
                pdq_heapsort_f64(mut v, begin, end, desc_mode)
                return
            }
            if l_size >= PDQ_INSERTION_THRESHOLD {
                swap_f64(mut v, begin, begin + (l_size >> 2))
                swap_f64(mut v, pivot_pos - 1, pivot_pos - (l_size >> 2))
            }
            if r_size >= PDQ_INSERTION_THRESHOLD {
                swap_f64(mut v, pivot_pos + 1, pivot_pos + 1 + (r_size >> 2))
                swap_f64(mut v, end - 1, end - (r_size >> 2))
            }
        } else if already_part {
            if pdq_partial_insertion_sort_f64(mut v, begin, pivot_pos, desc_mode) &&
                pdq_partial_insertion_sort_f64(mut v, pivot_pos + 1, end, desc_mode)
            {
                return
            }
        }
        if l_size < r_size {
            pdq_loop_f64(mut v, begin, pivot_pos, bad_allowed, leftmost, desc_mode)
            begin = pivot_pos + 1
            leftmost = false
        } else {
            pdq_loop_f64(mut v, pivot_pos + 1, end, bad_allowed, false, desc_mode)
            end = pivot_pos
        }
    }
}

fn sort_f64_impl(mut v: Vec[f64], desc_mode: bool) {
    let n = v.len()
    if n < 2 { return }
    if n >= RADIX_THRESHOLD {
        var keys = Vec[i64].with_capacity(n)
        var i: i64 = 0
        while i < n {
            keys.push(f64_to_sortable_i64(v[i]))
            i += 1
        }
        if desc_mode {
            desc(mut keys)
        } else {
            asc(mut keys)
        }
        i = 0
        while i < n {
            v[i] = sortable_i64_to_f64(keys[i])
            i += 1
        }
        return
    }
    pdq_loop_f64(mut v, 0, n, log2_floor(n) + 1, true, desc_mode)
}

/// Sorts `Vec[f64]` in ascending IEEE-754 totalOrder
/// (`-NaN < -Inf < negative < -0.0 < +0.0 < positive < +Inf < +NaN`).
pub fn sort_f64_asc(mut v: Vec[f64]) {
    sort_f64_impl(mut v, false)
}

/// Sorts `Vec[f64]` in descending IEEE-754 totalOrder
/// (`+NaN > +Inf > positive > +0.0 > -0.0 > negative > -Inf > -NaN`).
pub fn sort_f64_desc(mut v: Vec[f64]) {
    sort_f64_impl(mut v, true)
}

// ===========================================================================
// 6. 3-Way PDQSort on `StrVec` (Zero-Alloc Arena + 8-Byte SWAR Comparisons)
// ===========================================================================

fn pool_str_cmp(pool: Bytes, offs: Vec[i64], lens: Vec[i64], a_id: i64, b_id: i64, desc_mode: bool) -> i64 {
    if a_id == b_id { return 0 }
    let oa = offs[a_id]
    let la = lens[a_id]
    let ob = offs[b_id]
    let lb = lens[b_id]
    let mlen = if la < lb { la } else { lb }
    var k: i64 = 0
    var res: i64 = 0
    while k + 8 <= mlen {
        let wa = pool.read_u64_be(oa + k)
        let wb = pool.read_u64_be(ob + k)
        if wa != wb {
            res = if bits.ult(wa, wb) { -1 } else { 1 }
            return if desc_mode { -res } else { res }
        }
        k += 8
    }
    while k < mlen {
        let ba = pool[oa + k]
        let bb = pool[ob + k]
        if ba != bb {
            res = ba - bb
            return if desc_mode { -res } else { res }
        }
        k += 1
    }
    if la < lb { res = -1 } else if la > lb { res = 1 }
    if desc_mode { -res } else { res }
}

fn str_sort2(mut ord: Vec[i64], a: i64, b: i64, pool: Bytes, offs: Vec[i64], lens: Vec[i64], desc_mode: bool) {
    if pool_str_cmp(pool, offs, lens, ord[b], ord[a], desc_mode) < 0 {
        swap_i64(mut ord, a, b)
    }
}

fn str_sort3(mut ord: Vec[i64], a: i64, b: i64, c: i64, pool: Bytes, offs: Vec[i64], lens: Vec[i64], desc_mode: bool) {
    str_sort2(mut ord, a, b, pool, offs, lens, desc_mode)
    str_sort2(mut ord, b, c, pool, offs, lens, desc_mode)
    str_sort2(mut ord, a, b, pool, offs, lens, desc_mode)
}

fn str_insertion_sort(mut ord: Vec[i64], begin: i64, end: i64, pool: Bytes, offs: Vec[i64], lens: Vec[i64], desc_mode: bool) {
    if end - begin <= 1 { return }
    var cur = begin + 1
    while cur < end {
        let val = ord[cur]
        var sift = cur
        while sift > begin && pool_str_cmp(pool, offs, lens, val, ord[sift - 1], desc_mode) < 0 {
            ord[sift] = ord[sift - 1]
            sift -= 1
        }
        ord[sift] = val
        cur += 1
    }
}

fn str_heapsort(mut ord: Vec[i64], begin: i64, end: i64, pool: Bytes, offs: Vec[i64], lens: Vec[i64], desc_mode: bool) {
    let n = end - begin
    if n <= 1 { return }
    var i = (n >> 1) - 1
    while i >= 0 {
        var cur = i
        let val = ord[begin + cur]
        while true {
            var c = (cur << 1) + 1
            if c >= n { break }
            if c + 1 < n && pool_str_cmp(pool, offs, lens, ord[begin + c], ord[begin + c + 1], desc_mode) < 0 {
                c += 1
            }
            if pool_str_cmp(pool, offs, lens, val, ord[begin + c], desc_mode) >= 0 { break }
            ord[begin + cur] = ord[begin + c]
            cur = c
        }
        ord[begin + cur] = val
        i -= 1
    }
    var heap_end = n - 1
    while heap_end > 0 {
        let val = ord[begin + heap_end]
        ord[begin + heap_end] = ord[begin]
        var cur: i64 = 0
        while true {
            var c = (cur << 1) + 1
            if c >= heap_end { break }
            if c + 1 < heap_end && pool_str_cmp(pool, offs, lens, ord[begin + c], ord[begin + c + 1], desc_mode) < 0 {
                c += 1
            }
            if pool_str_cmp(pool, offs, lens, val, ord[begin + c], desc_mode) >= 0 { break }
            ord[begin + cur] = ord[begin + c]
            cur = c
        }
        ord[begin + cur] = val
        heap_end -= 1
    }
}

/// 3-way Pattern-Defeating Quicksort (Dutch National Flag + ninther + heapsort guard).
fn str_pdq3_loop(
    mut ord: Vec[i64],
    begin0: i64,
    end0: i64,
    bad0: i64,
    pool: Bytes,
    offs: Vec[i64],
    lens: Vec[i64],
    desc_mode: bool
) {
    var begin = begin0
    var end = end0
    var bad_allowed = bad0
    while true {
        let size = end - begin
        if size <= 16 {
            str_insertion_sort(mut ord, begin, end, pool, offs, lens, desc_mode)
            return
        }
        let s2 = size >> 1
        if size > PDQ_NINTHER_THRESHOLD {
            str_sort3(mut ord, begin, begin + s2, end - 1, pool, offs, lens, desc_mode)
            str_sort3(mut ord, begin + 1, begin + (s2 - 1), end - 2, pool, offs, lens, desc_mode)
            str_sort3(mut ord, begin + 2, begin + (s2 + 1), end - 3, pool, offs, lens, desc_mode)
            str_sort3(mut ord, begin + (s2 - 1), begin + s2, begin + (s2 + 1), pool, offs, lens, desc_mode)
            swap_i64(mut ord, begin, begin + s2)
        } else {
            str_sort3(mut ord, begin + s2, begin, end - 1, pool, offs, lens, desc_mode)
        }

        let pivot_id = ord[begin]
        var lt = begin
        var i = begin + 1
        var gt = end - 1
        while i <= gt {
            let cur_id = ord[i]
            let c = pool_str_cmp(pool, offs, lens, cur_id, pivot_id, desc_mode)
            if c < 0 {
                ord[i] = ord[lt]
                ord[lt] = cur_id
                lt += 1
                i += 1
            } else if c > 0 {
                ord[i] = ord[gt]
                ord[gt] = cur_id
                gt -= 1
            } else {
                i += 1
            }
        }

        let l_size = lt - begin
        let r_size = end - (gt + 1)
        let eq_size = (gt - lt) + 1
        // If entire partition was equal, we are done
        if l_size == 0 && r_size == 0 { return }

        // Check imbalance (only if non-equal elements dominate)
        if eq_size < (size >> 1) && ((l_size < (size >> 3)) || (r_size < (size >> 3))) {
            bad_allowed -= 1
            if bad_allowed <= 0 {
                if l_size > 1 { str_heapsort(mut ord, begin, lt, pool, offs, lens, desc_mode) }
                if r_size > 1 { str_heapsort(mut ord, gt + 1, end, pool, offs, lens, desc_mode) }
                return
            }
            if l_size >= 16 {
                swap_i64(mut ord, begin, begin + (l_size >> 2))
                swap_i64(mut ord, lt - 1, lt - (l_size >> 2))
            }
            if r_size >= 16 {
                swap_i64(mut ord, gt + 1, gt + 1 + (r_size >> 2))
                swap_i64(mut ord, end - 1, end - (r_size >> 2))
            }
        }

        if l_size < r_size {
            if l_size > 1 {
                str_pdq3_loop(mut ord, begin, lt, bad_allowed, pool, offs, lens, desc_mode)
            }
            begin = gt + 1
        } else {
            if r_size > 1 {
                str_pdq3_loop(mut ord, gt + 1, end, bad_allowed, pool, offs, lens, desc_mode)
            }
            end = lt
        }
    }
}

fn sort_str_impl(mut v: StrVec, desc_mode: bool) {
    let n = v.len()
    if n < 2 { return }
    var pool = Bytes.with_capacity(n * 16)
    var offs = Vec[i64].with_capacity(n)
    var lens = Vec[i64].with_capacity(n)
    var ord = Vec[i64].with_capacity(n)
    var i: i64 = 0
    while i < n {
        let s = v.get(i)
        offs.push(pool.len())
        lens.push(str.len(s))
        pool.push_str(s)
        ord.push(i)
        i += 1
    }
    str_pdq3_loop(mut ord, 0, n, log2_floor(n) + 1, pool, offs, lens, desc_mode)
    i = 0
    while i < n {
        let id = ord[i]
        v.set(i, pool.slice_str(offs[id], lens[id]))
        i += 1
    }
}

/// Sorts `StrVec` in ascending lexicographical UTF-8 byte order via 3-way PDQSort.
pub fn sort_str_asc(mut v: StrVec) {
    sort_str_impl(mut v, false)
}

/// Sorts `StrVec` in descending lexicographical UTF-8 byte order via 3-way PDQSort.
pub fn sort_str_desc(mut v: StrVec) {
    sort_str_impl(mut v, true)
}

// ===========================================================================
// 7. Generic Comparator PDQSort (`sort_by`)
// ===========================================================================

fn sort2_by(mut v: Vec[i64], a: i64, b: i64, cmp: fn(i64, i64) -> i64) {
    if cmp(v[b], v[a]) < 0 {
        swap_i64(mut v, a, b)
    }
}

fn sort3_by(mut v: Vec[i64], a: i64, b: i64, c: i64, cmp: fn(i64, i64) -> i64) {
    sort2_by(mut v, a, b, cmp)
    sort2_by(mut v, b, c, cmp)
    sort2_by(mut v, a, b, cmp)
}

fn pdq_insertion_sort_by(mut v: Vec[i64], begin: i64, end: i64, cmp: fn(i64, i64) -> i64) {
    if end - begin <= 1 { return }
    var cur = begin + 1
    while cur < end {
        let val = v[cur]
        var sift = cur
        while sift > begin && cmp(val, v[sift - 1]) < 0 {
            v[sift] = v[sift - 1]
            sift -= 1
        }
        v[sift] = val
        cur += 1
    }
}

fn pdq_partial_insertion_sort_by(mut v: Vec[i64], begin: i64, end: i64, cmp: fn(i64, i64) -> i64) -> bool {
    if end - begin <= 1 { return true }
    var limit: i64 = 0
    var cur = begin + 1
    while cur < end {
        let val = v[cur]
        if cmp(val, v[cur - 1]) < 0 {
            var sift = cur
            while sift > begin && cmp(val, v[sift - 1]) < 0 {
                v[sift] = v[sift - 1]
                sift -= 1
            }
            v[sift] = val
            limit += cur - sift
            if limit > 8 { return false }
        }
        cur += 1
    }
    true
}

fn pdq_heapsort_by(mut v: Vec[i64], begin: i64, end: i64, cmp: fn(i64, i64) -> i64) {
    let n = end - begin
    if n <= 1 { return }
    var i = (n >> 1) - 1
    while i >= 0 {
        var cur = i
        let val = v[begin + cur]
        while true {
            var c = (cur << 1) + 1
            if c >= n { break }
            if c + 1 < n && cmp(v[begin + c], v[begin + c + 1]) < 0 {
                c += 1
            }
            if cmp(val, v[begin + c]) >= 0 { break }
            v[begin + cur] = v[begin + c]
            cur = c
        }
        v[begin + cur] = val
        i -= 1
    }
    var heap_end = n - 1
    while heap_end > 0 {
        let val = v[begin + heap_end]
        v[begin + heap_end] = v[begin]
        var cur: i64 = 0
        while true {
            var c = (cur << 1) + 1
            if c >= heap_end { break }
            if c + 1 < heap_end && cmp(v[begin + c], v[begin + c + 1]) < 0 {
                c += 1
            }
            if cmp(val, v[begin + c]) >= 0 { break }
            v[begin + cur] = v[begin + c]
            cur = c
        }
        v[begin + cur] = val
        heap_end -= 1
    }
}

fn pdq_partition_right_by(mut v: Vec[i64], begin: i64, end: i64, cmp: fn(i64, i64) -> i64) -> i64 {
    let pivot = v[begin]
    var first = begin + 1
    var last = end
    while first < last && cmp(v[first], pivot) < 0 {
        first += 1
    }
    while first < last && !(cmp(v[last - 1], pivot) < 0) {
        last -= 1
    }
    let already_part = first >= last
    if !already_part {
        swap_i64(mut v, first, last - 1)
        first += 1
        last -= 1
        while true {
            while first < last && cmp(v[first], pivot) < 0 { first += 1 }
            while first < last && !(cmp(v[last - 1], pivot) < 0) { last -= 1 }
            if first >= last { break }
            swap_i64(mut v, first, last - 1)
            first += 1
            last -= 1
        }
    }
    let pivot_pos = first - 1
    v[begin] = v[pivot_pos]
    v[pivot_pos] = pivot
    (pivot_pos << 1) | (if already_part { 1 } else { 0 })
}

fn pdq_partition_left_by(mut v: Vec[i64], begin: i64, end: i64, cmp: fn(i64, i64) -> i64) -> i64 {
    let pivot = v[begin]
    var first = begin + 1
    var last = end
    while first < last && cmp(pivot, v[last - 1]) < 0 {
        last -= 1
    }
    while first < last && !(cmp(pivot, v[first]) < 0) {
        first += 1
    }
    while first < last {
        swap_i64(mut v, first, last - 1)
        first += 1
        last -= 1
        while first < last && cmp(pivot, v[last - 1]) < 0 { last -= 1 }
        while first < last && !(cmp(pivot, v[first]) < 0) { first += 1 }
    }
    let pivot_pos = first - 1
    v[begin] = v[pivot_pos]
    v[pivot_pos] = pivot
    pivot_pos
}

fn pdq_loop_by(mut v: Vec[i64], begin0: i64, end0: i64, bad0: i64, leftmost0: bool, cmp: fn(i64, i64) -> i64) {
    var begin = begin0
    var end = end0
    var bad_allowed = bad0
    var leftmost = leftmost0
    while true {
        let size = end - begin
        if size <= PDQ_INSERTION_THRESHOLD {
            pdq_insertion_sort_by(mut v, begin, end, cmp)
            return
        }
        let s2 = size >> 1
        if size > PDQ_NINTHER_THRESHOLD {
            sort3_by(mut v, begin, begin + s2, end - 1, cmp)
            sort3_by(mut v, begin + 1, begin + (s2 - 1), end - 2, cmp)
            sort3_by(mut v, begin + 2, begin + (s2 + 1), end - 3, cmp)
            sort3_by(mut v, begin + (s2 - 1), begin + s2, begin + (s2 + 1), cmp)
            swap_i64(mut v, begin, begin + s2)
        } else {
            sort3_by(mut v, begin + s2, begin, end - 1, cmp)
        }
        if !leftmost && !(cmp(v[begin - 1], v[begin]) < 0) {
            begin = pdq_partition_left_by(mut v, begin, end, cmp) + 1
            continue
        }
        let packed = pdq_partition_right_by(mut v, begin, end, cmp)
        let pivot_pos = packed >> 1
        let already_part = (packed & 1) != 0
        let l_size = pivot_pos - begin
        let r_size = end - (pivot_pos + 1)
        let highly_unbalanced = (l_size < (size >> 3)) || (r_size < (size >> 3))
        if highly_unbalanced {
            bad_allowed -= 1
            if bad_allowed <= 0 {
                pdq_heapsort_by(mut v, begin, end, cmp)
                return
            }
            if l_size >= PDQ_INSERTION_THRESHOLD {
                swap_i64(mut v, begin, begin + (l_size >> 2))
                swap_i64(mut v, pivot_pos - 1, pivot_pos - (l_size >> 2))
            }
            if r_size >= PDQ_INSERTION_THRESHOLD {
                swap_i64(mut v, pivot_pos + 1, pivot_pos + 1 + (r_size >> 2))
                swap_i64(mut v, end - 1, end - (r_size >> 2))
            }
        } else if already_part {
            if pdq_partial_insertion_sort_by(mut v, begin, pivot_pos, cmp) &&
                pdq_partial_insertion_sort_by(mut v, pivot_pos + 1, end, cmp)
            {
                return
            }
        }
        if l_size < r_size {
            pdq_loop_by(mut v, begin, pivot_pos, bad_allowed, leftmost, cmp)
            begin = pivot_pos + 1
            leftmost = false
        } else {
            pdq_loop_by(mut v, pivot_pos + 1, end, bad_allowed, false, cmp)
            end = pivot_pos
        }
    }
}

/// Sorts `v` in place using comparator `cmp(a, b)` (`< 0` if `a < b`, `0` if equal, `> 0` if `a > b`)
/// via Pattern-Defeating Quicksort with heapsort O(N log N) fallback.
pub fn sort_by(mut v: Vec[i64], cmp: fn(i64, i64) -> i64) {
    let n = v.len()
    if n < 2 { return }
    pdq_loop_by(mut v, 0, n, log2_floor(n) + 1, true, cmp)
}

// ===========================================================================
// 8. Predicates & Binary Search
// ===========================================================================

/// Returns `true` iff `v` is sorted in non-decreasing order.
pub fn is_sorted(v: Vec[i64]) -> bool {
    let n = v.len()
    var i: i64 = 1
    while i < n {
        if v[i - 1] > v[i] {
            return false
        }
        i += 1
    }
    true
}

/// Binary searches sorted `v` for `target`; returns matching index or `-1` if absent.
pub fn binary_search(v: Vec[i64], target: i64) -> i64 {
    var lo: i64 = 0
    var hi: i64 = v.len()
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1)
        let cur = v[mid]
        if cur < target {
            lo = mid + 1
        } else if cur > target {
            hi = mid
        } else {
            return mid
        }
    }
    -1
}

/// Returns first index `i` where `v[i] >= target` (or `v.len()` if all elements `< target`).
pub fn lower_bound(v: Vec[i64], target: i64) -> i64 {
    var lo: i64 = 0
    var hi: i64 = v.len()
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1)
        if v[mid] < target {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    lo
}

/// Returns first index `i` where `v[i] > target` (or `v.len()` if all elements `<= target`).
pub fn upper_bound(v: Vec[i64], target: i64) -> i64 {
    var lo: i64 = 0
    var hi: i64 = v.len()
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1)
        if v[mid] <= target {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    lo
}
