//! Grace Sorting & Binary Search (`std.sort`).
//!
//! Backed by a branchless Pattern-Defeating Quicksort (`pdqsort`):
//! - O(n log n) worst-case guaranteed via heapsort fallback on bad pivots
//! - O(n) on already-sorted, reverse-sorted, and all-equal inputs
//! - Block-partitioning (BlockQuicksort) eliminating branch mispredictions
//! - Insertion sort cutoff for small partitions (`<= 24`) & Tukey Ninther pivots

/// Sorts `v` in ascending order using branchless `pdqsort`.
pub fn sort_i64(mut v: Vec[i64]) {
    sort.i64_asc(v)
}

/// Sorts `v` in descending order using branchless `pdqsort`.
pub fn sort_i64_desc(mut v: Vec[i64]) {
    sort.i64_desc(v)
}

/// Returns `true` if `v` is sorted in non-decreasing order.
pub fn is_sorted_i64(v: Vec[i64]) -> bool {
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

/// Binary searches sorted `v` for `target`; returns index or `-1` if absent.
pub fn binary_search_i64(v: Vec[i64], target: i64) -> i64 {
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

/// First index `i` where `v[i] >= target` (or `v.len()` if all elements `< target`).
pub fn lower_bound_i64(v: Vec[i64], target: i64) -> i64 {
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

/// First index `i` where `v[i] > target` (or `v.len()` if all elements `<= target`).
pub fn upper_bound_i64(v: Vec[i64], target: i64) -> i64 {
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

/// Partitions `v` in O(n) expected time so `v[k]` holds the `k`-th smallest element.
pub fn nth_element_i64(mut v: Vec[i64], k: i64) -> i64 {
    sort.nth_i64(v, k)
}
