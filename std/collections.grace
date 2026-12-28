//! Grace High-Performance Zero-RC Collections (`std.collections`).
//!
//! All collections are uniquely owned with deterministic RAII scope-exit drops
//! and zero hidden reference counting or implicit clones:
//! - `Vec[T]`      : Stack-unboxed 24B `{ ptr, len, cap }` growable array
//! - `HashMap`     : 16-way SSE2 SwissTable open-addressing map (WyHash)
//! - `SecureMap`   : 16-way SSE2 SwissTable with keyed SipHash-1-3 (DoS-resistant)
//! - `StrMap`      : String-keyed 16-way SSE2 SwissTable
//! - `Dict`        : String->String 16-way SSE2 SwissTable
//! - `HashSet`     : 16-way SSE2 SwissTable set
//! - `Deque`       : Power-of-2 ring buffer (`push/pop` both ends in O(1))
//! - `BinaryHeap`  : Cache-friendly 4-ary max-heap (`push`, `pop`, `peek`)

/// Sums all `i64` elements in `v` (DBM proves loop bounds for AVX2 vectorization).
pub fn sum_i64(v: Vec[i64]) -> i64 {
    var acc: i64 = 0
    for i in 0..v.len() {
        acc += v[i]
    }
    acc
}

/// Returns the minimum value in non-empty `v`, or `default_val` if empty.
pub fn min_i64(v: Vec[i64], default_val: i64) -> i64 {
    let n = v.len()
    if n == 0 {
        return default_val
    }
    var m = v[0]
    for i in 1..n {
        if v[i] < m {
            m = v[i]
        }
    }
    m
}

/// Returns the maximum value in non-empty `v`, or `default_val` if empty.
pub fn max_i64(v: Vec[i64], default_val: i64) -> i64 {
    let n = v.len()
    if n == 0 {
        return default_val
    }
    var m = v[0]
    for i in 1..n {
        if v[i] > m {
            m = v[i]
        }
    }
    m
}

/// Reverses `v` in place in O(n) time and O(1) memory.
pub fn reverse(mut v: Vec[i64]) {
    let n = v.len()
    if n <= 1 {
        return
    }
    var lo: i64 = 0
    var hi: i64 = n - 1
    while lo < hi {
        let tmp = v[lo]
        v[lo] = v[hi]
        v[hi] = tmp
        lo += 1
        hi -= 1
    }
}
