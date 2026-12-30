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
// 3. Hybrid 8-bit / 11-bit LSD Radix Sort for `Vec[i64]` (`n >= 2048`)
// ===========================================================================

fn radix_prefix_sum(mut hist: Vec[i64], base: i64, buckets: i64, n: i64) -> bool {
    var sum: i64 = 0
    var active = true
    var b: i64 = 0
    while b < buckets {
        let c = hist[base + b]
        if c == n {
            active = false
        }
        hist[base + b] = sum
        sum += c
        b += 1
    }
    active
}

fn radix_scatter(
    src: Vec[i64],
    mut dst: Vec[i64],
    mut hist: Vec[i64],
    hbase: i64,
    shift: i64,
    bmask: i64,
    key_mask: i64
) {
    let n = src.len()
    var i: i64 = 0
    while i < n {
        let x = src[i]
        let u = x ^ key_mask
        let idx = hbase + (bits.lshr(u, shift) & bmask)
        let pos = hist[idx]
        hist[idx] = pos + 1
        dst[pos] = x
        i += 1
    }
}

fn radix_copy_back(src: Vec[i64], mut dst: Vec[i64]) {
    let n = src.len()
    var i: i64 = 0
    while i < n {
        dst[i] = src[i]
        i += 1
    }
}

/// 8-bit LSD Radix Sort (8 passes max, 256 buckets = 2 KiB L1-hot) for `2048 <= n < 8192`.
fn radix_sort_8bit(mut v: Vec[i64], desc_mode: bool) {
    let n = v.len()
    let key_mask = if desc_mode { DESC_MASK } else { SIGN_BIT }
    var hist = Vec[i64].zeroed(2048) // 8 * 256

    // Single fused pass: check sorted/reversed + compute all 8 byte histograms
    var is_asc = true
    var is_rev = true
    var prev = v[0]
    let u0 = prev ^ key_mask
    hist[u0 & 255] += 1
    hist[256 + (bits.lshr(u0, 8) & 255)] += 1
    hist[512 + (bits.lshr(u0, 16) & 255)] += 1
    hist[768 + (bits.lshr(u0, 24) & 255)] += 1
    hist[1024 + (bits.lshr(u0, 32) & 255)] += 1
    hist[1280 + (bits.lshr(u0, 40) & 255)] += 1
    hist[1536 + (bits.lshr(u0, 48) & 255)] += 1
    hist[1792 + (bits.lshr(u0, 56) & 255)] += 1

    var i: i64 = 1
    while i < n {
        let x = v[i]
        if desc_mode {
            if prev < x { is_asc = false }
            if prev > x { is_rev = false }
        } else {
            if prev > x { is_asc = false }
            if prev < x { is_rev = false }
        }
        prev = x
        let u = x ^ key_mask
        hist[u & 255] += 1
        hist[256 + (bits.lshr(u, 8) & 255)] += 1
        hist[512 + (bits.lshr(u, 16) & 255)] += 1
        hist[768 + (bits.lshr(u, 24) & 255)] += 1
        hist[1024 + (bits.lshr(u, 32) & 255)] += 1
        hist[1280 + (bits.lshr(u, 40) & 255)] += 1
        hist[1536 + (bits.lshr(u, 48) & 255)] += 1
        hist[1792 + (bits.lshr(u, 56) & 255)] += 1
        i += 1
    }
    if is_asc { return }
    if is_rev {
        reverse_i64(mut v)
        return
    }

    var tmp = Vec[i64].zeroed(n)
    var in_tmp = false
    var pass: i64 = 0
    while pass < 8 {
        let hbase = pass * 256
        if radix_prefix_sum(mut hist, hbase, 256, n) {
            let shift = pass * 8
            if !in_tmp {
                radix_scatter(v, mut tmp, mut hist, hbase, shift, 255, key_mask)
            } else {
                radix_scatter(tmp, mut v, mut hist, hbase, shift, 255, key_mask)
            }
            in_tmp = !in_tmp
        }
        pass += 1
    }
    if in_tmp {
        radix_copy_back(tmp, mut v)
    }
}

/// 11-bit LSD Radix Sort (6 passes max: 11+11+11+11+11+9 bits = 64 bits, 25% less memory traffic!).
fn radix_sort_11bit(mut v: Vec[i64], desc_mode: bool) {
    let n = v.len()
    let key_mask = if desc_mode { DESC_MASK } else { SIGN_BIT }
    var hist = Vec[i64].zeroed(10752) // 5 * 2048 + 512

    // Single fused pass: check sorted/reversed + compute all 6 digit histograms
    var is_asc = true
    var is_rev = true
    var prev = v[0]
    let u0 = prev ^ key_mask
    hist[u0 & 2047] += 1
    hist[2048 + (bits.lshr(u0, 11) & 2047)] += 1
    hist[4096 + (bits.lshr(u0, 22) & 2047)] += 1
    hist[6144 + (bits.lshr(u0, 33) & 2047)] += 1
    hist[8192 + (bits.lshr(u0, 44) & 2047)] += 1
    hist[10240 + (bits.lshr(u0, 55) & 511)] += 1

    var i: i64 = 1
    while i < n {
        let x = v[i]
        if desc_mode {
            if prev < x { is_asc = false }
            if prev > x { is_rev = false }
        } else {
            if prev > x { is_asc = false }
            if prev < x { is_rev = false }
        }
        prev = x
        let u = x ^ key_mask
        hist[u & 2047] += 1
        hist[2048 + (bits.lshr(u, 11) & 2047)] += 1
        hist[4096 + (bits.lshr(u, 22) & 2047)] += 1
        hist[6144 + (bits.lshr(u, 33) & 2047)] += 1
        hist[8192 + (bits.lshr(u, 44) & 2047)] += 1
        hist[10240 + (bits.lshr(u, 55) & 511)] += 1
        i += 1
    }
    if is_asc { return }
    if is_rev {
        reverse_i64(mut v)
        return
    }

    var tmp = Vec[i64].zeroed(n)
    var in_tmp = false
    var pass: i64 = 0
    while pass < 6 {
        let hbase = pass * 2048
        let buckets = if pass == 5 { 512 } else { 2048 }
        let bmask = buckets - 1
        if radix_prefix_sum(mut hist, hbase, buckets, n) {
            let shift = pass * 11
            if !in_tmp {
                radix_scatter(v, mut tmp, mut hist, hbase, shift, bmask, key_mask)
            } else {
                radix_scatter(tmp, mut v, mut hist, hbase, shift, bmask, key_mask)
            }
            in_tmp = !in_tmp
        }
        pass += 1
    }
    if in_tmp {
        radix_copy_back(tmp, mut v)
    }
}

/// Sorts `v` in ascending order using Hybrid 8/11-bit LSD Radix Sort (`n >= 2048`) + PDQSort.
pub fn asc(mut v: Vec[i64]) {
    let n = v.len()
    if n < 2 { return }
    if n >= RADIX11_THRESHOLD {
        radix_sort_11bit(mut v, false)
        return
    }
    if n >= RADIX_THRESHOLD {
        radix_sort_8bit(mut v, false)
        return
    }
    pdq_loop_i64(mut v, 0, n, log2_floor(n) + 1, true, false)
}

/// Sorts `v` in descending order using Hybrid 8/11-bit LSD Radix Sort (`n >= 2048`) + PDQSort.
pub fn desc(mut v: Vec[i64]) {
    let n = v.len()
    if n < 2 { return }
    if n >= RADIX11_THRESHOLD {
        radix_sort_11bit(mut v, true)
        return
    }
    if n >= RADIX_THRESHOLD {
        radix_sort_8bit(mut v, true)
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
